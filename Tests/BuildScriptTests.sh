#!/bin/zsh
# Tests build.sh without compiling or signing: each case runs on a copy of the repo in a temp folder whose
# path has spaces, with a stand-in binary (EASYUNQUARANTINE_PREBUILT_BINARY), a stub codesign (CODESIGN) and a
# stub embed-sparkle.sh (EMBED_SPARKLE). Release builds: Tests/ReleaseScriptTests.sh.
#   Tests/BuildScriptTests.sh          the stubbed cases (a few seconds)
#   REAL_BUILD=1 Tests/BuildScriptTests.sh   also runs the real ./build.sh in this checkout and checks the binary
set -uo pipefail
REPO=${0:A:h:h}
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/easyunquarantine build tests.XXXXXX")
trap 'rm -rf "$ROOT"' EXIT
FAILED=0 PASSED=0

cat > "$ROOT/codesign" <<'EOF'
#!/bin/zsh
print -r -- "codesign $*" >> "$CALLS"
# Each argument on its own, so "--options runtime" passed as one word shows (real codesign rejects it).
print -r -- "codesign-argv ${(j:|:)@}" >> "$CALLS"
EOF
cat > "$ROOT/embed-sparkle" <<'EOF2'
#!/bin/zsh
print -r -- "embed $*" >> "$CALLS"
EOF2
chmod +x "$ROOT/codesign" "$ROOT/embed-sparkle"
print '#!/bin/sh\necho stand-in' > "$ROOT/stand-in binary"
chmod +x "$ROOT/stand-in binary"

DEV='  1) AAAA "Apple Development: Jane Doe (TEAM1)"'
DID='  2) BBBB "Developer ID Application: Jane Doe (TEAM1)"'

check() { if eval "$2"; then PASSED=$((PASSED + 1)); else FAILED=$((FAILED + 1)); print -u2 "FAIL: $1"; fi }

# Runs build.sh in a fresh copy: `run VAR=value … [-- build.sh options]`; sets $COPY, $OUT and $STATUS.
run() {
    local -a vars opts
    while (( $# )) && [[ $1 != -- ]]; do vars+=("$1"); shift; done
    (( $# )) && shift
    opts=("$@")
    COPY="$ROOT/repo copy $RANDOM"
    mkdir -p "$COPY"
    (cd "$REPO" && tar cf - --exclude .build --exclude build --exclude .git .) | (cd "$COPY" && tar xf -)
    export CALLS=$COPY/calls
    : > "$CALLS"
    OUT=$(cd "$COPY" && env CODESIGN="$ROOT/codesign" EMBED_SPARKLE="$ROOT/embed-sparkle" SPARKLE_FRAMEWORK="/fw dir/Sparkle.framework" EASYUNQUARANTINE_PREBUILT_BINARY="$ROOT/stand-in binary" "${vars[@]}" ./build.sh "${opts[@]}" 2>&1)
    STATUS=$?
}
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$COPY/build/EasyUnquarantine.app/Contents/Info.plist" 2>/dev/null }

# The bundle: binary, Info.plist with the versions written, both string tables and the Quick Action.
run BUILD_NUMBER=42 CODESIGN_IDENTITIES="$DEV"$'\n'"$DID"
APP=$COPY/build/EasyUnquarantine.app/Contents
check "development build succeeds ($OUT)" '[[ $STATUS == 0 ]]'
check "binary copied" '[[ $(cat "$APP/MacOS/EasyUnquarantine") == *"echo stand-in"* && -x $APP/MacOS/EasyUnquarantine ]]'
check "bundle id" '[[ $(plist CFBundleIdentifier) == de.sakros.EasyUnquarantine ]]'
check "build number" '[[ $(plist CFBundleVersion) == 42 ]]'
check "short version from VERSION" '[[ $(plist CFBundleShortVersionString) == $(<$REPO/VERSION) ]]'
check "no update feed in development builds" '[[ -z $(plist SUFeedURL) && -z $(plist SUPublicEDKey) ]]'
check "Sparkle embedded before the app is signed" '[[ $(head -1 "$CALLS") == "embed build/EasyUnquarantine.app --sign AAAA --framework /fw dir/Sparkle.framework" ]]'
check "license and notices bundled" '[[ -s $APP/Resources/LICENSE && -s $APP/Resources/en.lproj/THIRD_PARTY_NOTICES.md && -s $APP/Resources/de.lproj/THIRD_PARTY_NOTICES.md && ! -e $APP/Resources/THIRD_PARTY_NOTICES.md ]]'
check "macOS 15" '[[ $(plist LSMinimumSystemVersion) == 15.0 ]]'
check "opens any item" '[[ $(plist CFBundleDocumentTypes:0:LSItemContentTypes:0) == public.item ]]'
for lang in en de; do
    check "$lang strings" '[[ -s $APP/Resources/$lang.lproj/Localizable.strings ]] && plutil -lint -s "$APP/Resources/$lang.lproj/Localizable.strings"'
done
check "icon" '[[ $(plist CFBundleIconFile) == AppIcon && -s $APP/Resources/AppIcon.icns ]]'
check "Quick Action template" '[[ -f "$APP/Resources/Remove Quarantine.workflow/Contents/document.wflow" && -f "$APP/Resources/Remove Quarantine.workflow/Contents/Info.plist" ]]'
check "Quick Action only opens the app" 'grep -q "exec /usr/bin/open -b de.sakros.EasyUnquarantine" "$APP/Resources/Remove Quarantine.workflow/Contents/document.wflow"'
check "hardened runtime passed as two arguments" 'grep -qx "codesign-argv --force|--options|runtime|--sign|AAAA|build/EasyUnquarantine.app" "$CALLS"'
check "signed with hardened runtime and Apple Development, by hash" 'grep -qx "codesign --force --options runtime --sign AAAA build/EasyUnquarantine.app" "$CALLS" && [[ $OUT == *"signed with: Apple Development: Jane Doe (TEAM1)" ]]'
run BUILD_NUMBER=1 CODESIGN_IDENTITIES='  1) CCCC "Apple Development: Jane Doe (TEAM1)"'$'\n'"$DEV"
check "two certificates with one name: the first one's hash" 'grep -q -- "--sign CCCC " "$CALLS"'

# Signing identity fallbacks.
run BUILD_NUMBER=1 CODESIGN_IDENTITIES="$DID"
check "Developer ID when there is no Apple Development identity" 'grep -q -- "--sign BBBB " "$CALLS"'
run BUILD_NUMBER=1 CODESIGN_IDENTITIES="     0 valid identities found"
check "ad hoc without identities" '[[ $STATUS == 0 && $OUT == *"signed with: ad-hoc" ]] && grep -q -- "--sign - build/EasyUnquarantine.app" "$CALLS"'

# Bad input.
run BUILD_NUMBER=12a CODESIGN_IDENTITIES=""
check "rejects a build number that is not a whole number" '[[ $STATUS != 0 && $OUT == *"whole number"* && ! -s $CALLS ]]'
run BUILD_NUMBER=1 VERSION_OVERRIDE=1.0 CODESIGN_IDENTITIES=""
check "rejects a version that is not MAJOR.MINOR.PATCH" '[[ $STATUS != 0 && $OUT == *"MAJOR.MINOR.PATCH"* && ! -s $CALLS ]]'
run BUILD_NUMBER=1 VERSION_OVERRIDE=9.8.7 CODESIGN_IDENTITIES=""
check "VERSION_OVERRIDE stamps a development build" '[[ $STATUS == 0 && $(plist CFBundleShortVersionString) == 9.8.7 ]]'
run BUILD_NUMBER=1 CODESIGN_IDENTITIES="" -- --bogus
check "rejects unknown options" '[[ $STATUS != 0 && $OUT == *"unknown option"* ]]'

# --install, into a temp folder: replaces the old app; a failed copy leaves the old app in place.
DEST="$ROOT/Applications dir"
mkdir -p "$DEST/EasyUnquarantine.app/Contents"
print old > "$DEST/EasyUnquarantine.app/Contents/marker"
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL=true OPEN="print -r -- opened" -- --install
check "--install replaces the app" '[[ $STATUS == 0 && ! -e $DEST/EasyUnquarantine.app/Contents/marker && -x $DEST/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine ]]'
check "--install opens the installed app" '[[ $OUT == *"opened $DEST/EasyUnquarantine.app"* ]]'
check "--install leaves no staging copy" '[[ $(ls -A "$DEST") == EasyUnquarantine.app ]]'
print old > "$DEST/EasyUnquarantine.app/Contents/marker"
chmod a-w "$DEST"
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL=false OPEN=false -- --install
chmod u+w "$DEST"
check "a failed copy keeps the installed app" '[[ $STATUS != 0 && $OUT == *"unchanged"* && -e $DEST/EasyUnquarantine.app/Contents/marker ]]'
# An old app with a file that can't be deleted is moved aside whole; the new app still goes in.
chflags uchg "$DEST/EasyUnquarantine.app/Contents/marker"
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL=true OPEN=true -- --install
check "a locked old app never leaves half an app" '[[ $STATUS == 0 && $OUT == *"couldn'"'"'t delete the old app"* && -x $DEST/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine && ! -e $DEST/EasyUnquarantine.app/Contents/marker && -n $(print -r -- "$DEST"/.EasyUnquarantine.app.old.*/EasyUnquarantine.app/Contents/marker(N)) ]]'
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL=true OPEN=true -- --install
check "an undeletable old copy doesn't block the next install" '[[ $STATUS == 0 && -x $DEST/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine ]]'
chflags -R nouchg "$DEST"
# A dangling symlink where the app goes is moved aside like an app.
rm -rf "$DEST/EasyUnquarantine.app"; ln -s "$ROOT/nowhere" "$DEST/EasyUnquarantine.app"
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL=true OPEN=true -- --install
check "--install replaces a dangling symlink" '[[ $STATUS == 0 && ! -L $DEST/EasyUnquarantine.app && -x $DEST/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine ]]'
# Another install's staging copy is never touched: each install stages in a fresh folder of its own.
rm -rf "$DEST"/.EasyUnquarantine.app.old.*(N)
mkdir -p "$DEST/.EasyUnquarantine.app.installing/EasyUnquarantine.app" "$DEST/.EasyUnquarantine.app.installing.other/EasyUnquarantine.app"
touch "$DEST/.EasyUnquarantine.app.installing/EasyUnquarantine.app/theirs" "$DEST/.EasyUnquarantine.app.installing.other/EasyUnquarantine.app/theirs"
# build.sh splits PKILL into words, so the stub lives at a path without spaces.
STUB=$(mktemp /tmp/eunq-list-stages.XXXXXX)
print -r -- '#!/bin/zsh
print -rl -- "$INSTALL_DIR"/.EasyUnquarantine.app.installing.*/EasyUnquarantine.app(N)' > "$STUB"; chmod +x "$STUB"
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL="$STUB" OPEN=true -- --install
rm -f "$STUB"
check "--install stages in a fresh folder" '[[ $STATUS == 0 && $(print -r -- "$OUT" | grep -c "installing\.[A-Za-z0-9]\{6\}/EasyUnquarantine.app") == 1 ]]'
check "--install leaves another install's staging copy alone" '[[ -e $DEST/.EasyUnquarantine.app.installing/EasyUnquarantine.app/theirs && -e $DEST/.EasyUnquarantine.app.installing.other/EasyUnquarantine.app/theirs && -x $DEST/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine ]]'
check "--install removes its own staging folder" '[[ $(print -rl -- "$DEST"/.EasyUnquarantine.app.installing.*(N)) == $DEST/.EasyUnquarantine.app.installing.other ]]'
# Another install puts its app in place between the check and the move: mv would nest ours inside it. Stub mv
# lets the other app appear just before the move into place.
OTHER_MV=$(mktemp /tmp/eunq-mv.XXXXXX)
print -r -- '#!/bin/zsh
if [[ $1 == *.installing.*/EasyUnquarantine.app && ! -e $2 ]]; then mkdir -p "$2/Contents"; touch "$2/Contents/theirs"; fi
exec /bin/mv "$@"' > "$OTHER_MV"; chmod +x "$OTHER_MV"
MVDIR=$(mktemp -d /tmp/eunq-mvdir.XXXXXX); ln -s "$OTHER_MV" "$MVDIR/mv"
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL=true OPEN=true PATH="$MVDIR:$PATH" -- --install
check "--install never nests its app in another install's" '[[ $STATUS != 0 && $OUT == *"another install"* && -e $DEST/EasyUnquarantine.app/Contents/theirs && ! -e $DEST/EasyUnquarantine.app/EasyUnquarantine.app ]]'
# The other way round: ours is in place and the other install nests its app in ours. Ours is installed; the
# nested app is the other install's to take out, never deleted by ours.
print -r -- '#!/bin/zsh
/bin/mv "$@" || exit
if [[ $1 == *.installing.*/EasyUnquarantine.app ]]; then mkdir -p "$2/EasyUnquarantine.app/Contents"; touch "$2/EasyUnquarantine.app/Contents/theirs"; fi' > "$OTHER_MV"
rm -rf "$DEST/EasyUnquarantine.app"
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL=true OPEN=true PATH="$MVDIR:$PATH" -- --install
check "--install keeps its app when another install's nests in it" '[[ $STATUS == 0 && -x $DEST/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine && -e $DEST/EasyUnquarantine.app/EasyUnquarantine.app/Contents/theirs ]]'
# The move into place fails, and while the old app is put back another install's app appears: the old app is
# never nested in it, but stays whole in the folder it was moved aside to.
print -r -- '#!/bin/zsh
[[ $1 == *.installing.*/EasyUnquarantine.app ]] && exit 1
if [[ $1 == *.old.*/EasyUnquarantine.app && $2 != */ && ! -e $2 ]]; then mkdir -p "$2/Contents"; touch "$2/Contents/theirs"; fi
exec /bin/mv "$@"' > "$OTHER_MV"
rm -rf "$DEST/EasyUnquarantine.app" "$DEST"/.EasyUnquarantine.app.old.*(N)
mkdir -p "$DEST/EasyUnquarantine.app/Contents"; touch "$DEST/EasyUnquarantine.app/Contents/marker"
run BUILD_NUMBER=7 CODESIGN_IDENTITIES="" INSTALL_DIR="$DEST" PKILL=true OPEN=true PATH="$MVDIR:$PATH" -- --install
check "putting the old app back never nests it in another install's" '[[ $STATUS != 0 && -e $DEST/EasyUnquarantine.app/Contents/theirs && ! -e $DEST/EasyUnquarantine.app/EasyUnquarantine.app && -n $(print -r -- "$DEST"/.EasyUnquarantine.app.old.*/EasyUnquarantine.app/Contents/marker(N)) ]]'
rm -rf "$OTHER_MV" "$MVDIR"

# Optional: the real build in this checkout is an arm64 binary.
if [[ ${REAL_BUILD:-0} == 1 ]]; then
    (cd "$REPO" && ./build.sh > "$ROOT/real.log" 2>&1); REAL=$?
    check "real build succeeds" '[[ $REAL == 0 ]] || { cat "$ROOT/real.log"; false }'
    check "arm64 only" '[[ $(lipo -archs "$REPO/build/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine") == arm64 ]]'
    check "signature valid" 'codesign --verify --strict "$REPO/build/EasyUnquarantine.app"'
fi

print "build.sh tests: $PASSED passed, $FAILED failed"
(( FAILED == 0 ))
