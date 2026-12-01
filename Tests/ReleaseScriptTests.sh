#!/bin/zsh
# Tests build.sh without Apple's services: every run uses a copy of the repo in a temp folder whose
# path has spaces, a prebuilt stand-in binary and stubbed codesign/notarytool/stapler/spctl,
# embed-sparkle.sh and generate_appcast.
#   Tests/BuildScriptTests.sh
set -uo pipefail
# Fixture commits never depend on the user's git identity (or user.useConfigOnly).
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
REPO=${0:A:h:h}
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/easyunquarantine release tests.XXXXXX")
trap 'rm -rf "$ROOT"' EXIT
STUBS=$ROOT/stubs
mkdir -p "$STUBS"
FAILED=0 PASSED=0

# Stubs log their arguments to $CALLS; their behaviour comes from STUB_* variables.
cat > "$STUBS/codesign" <<'EOF'
#!/bin/zsh
print -r -- "codesign $*" >> "$CALLS"
EOF
cat > "$STUBS/notarytool" <<'EOF'
#!/bin/zsh
print -r -- "notarytool $*" >> "$CALLS"
for (( i = 1; i < $#; i++ )); do
    [[ ${@[i]} == --key && -f ${@[i+1]} ]] && print -r -- "keyfile ${@[i+1]} mode $(stat -f %Lp "${@[i+1]}") $(<"${@[i+1]}")" >> "$CALLS"
done
[[ $1 == log ]] && { echo "stub notary log"; exit 0; }
[[ ${STUB_SUBMIT_FAIL:-0} == 1 ]] && exit 1
print -r -- "{\"id\":\"abc-123\",\"status\":\"${STUB_STATUS:-Accepted}\"}"
EOF
cat > "$STUBS/stapler" <<'EOF'
#!/bin/zsh
print -r -- "stapler $*" >> "$CALLS"
[[ $1 == staple && ${STUB_STAPLE_FAIL:-0} == 1 ]] && exit 1
exit 0
EOF
cat > "$STUBS/spctl" <<'EOF'
#!/bin/zsh
print -r -- "spctl $*" >> "$CALLS"
exit ${STUB_SPCTL_EXIT:-0}
EOF
cat > "$STUBS/embed-sparkle" <<'EOF'
#!/bin/zsh
print -r -- "embed $*" >> "$CALLS"
[[ -n ${SPARKLE_PRIVATE_KEY:-} ]] && print -r -- "LEAK: embed-sparkle got SPARKLE_PRIVATE_KEY" >> "$CALLS"
[[ -n ${NOTARY_KEY_P8:-} ]] && print -r -- "LEAK: embed-sparkle got NOTARY_KEY_P8" >> "$CALLS"
true
EOF
mkdir -p "$STUBS/sparkle-bin"
# Signs a file with an Ed25519 private key, as Sparkle's tools do: a 32-byte seed (generate_keys -x), or a
# 96-byte legacy key, modelled as signing material first and a public-key suffix last (only the first 32
# bytes sign, so a legacy key whose suffix matches but whose material doesn't still signs wrongly).
# Ed25519 through CryptoKit, compiled once (CI's OpenSSL 1.1.1 can't sign Ed25519).
export ED25519=$ROOT/ed25519
swiftc -O "$REPO/Tests/Support/ed25519.swift" -o "$ED25519" || { print -u2 "cannot build the Ed25519 helper"; exit 1; }
cat > "$STUBS/ed-sign" <<'EOF'
#!/bin/zsh
seed=$1 file=$2 dir=$(mktemp -d)
print -rn -- "$seed" | base64 -D > "$dir/raw" 2>/dev/null || { rm -rf "$dir"; exit 1; }
case $(wc -c < "$dir/raw" | tr -d ' ') in
    32|96) head -c 32 "$dir/raw" > "$dir/seed" ;;
    *) rm -rf "$dir"; exit 1 ;;
esac
"$ED25519" sign "$(base64 < "$dir/seed")" "$file"
rm -rf "$dir"
EOF
cat > "$STUBS/sparkle-bin/sign_update" <<'EOF'
#!/bin/zsh
print -r -- "sign_update $*" >> "$CALLS"
# The real tool only exists once `swift build` has fetched Sparkle, so build.sh must not need it earlier.
[[ -e build/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine ]] || { print -r -- "sign_update before the build" >> "$CALLS"; exit 1; }
"${0:A:h:h}/ed-sign" "$(cat)" "${@[-1]}"
EOF
cat > "$STUBS/sparkle-bin/generate_appcast" <<'EOF'
#!/bin/zsh
key=$(cat)
print -r -- "generate_appcast $*" >> "$CALLS"
print -r -- "stdin $key" >> "$CALLS"
print -r -- "archives $(ls "${@[-1]}")" >> "$CALLS"
out=${@[(i)-o]}; out=${@[out+1]}
pre=${@[${@[(i)--download-url-prefix]}+1]}
zip=$(ls "${@[-1]}" | grep '\.zip$' | head -1)
unzip -p "${@[-1]}/$zip" EasyUnquarantine.app/Contents/Info.plist > "$CALLS.plist"
plist() { plutil -extract "$1" raw -o - "$CALLS.plist" }
ver="<sparkle:version>${APPCAST_BUILD-$(plist CFBundleVersion)}</sparkle:version><sparkle:shortVersionString>$(plist CFBundleShortVersionString)</sparkle:shortVersionString><sparkle:minimumSystemVersion>${APPCAST_MINOS-$(plist LSMinimumSystemVersion)}</sparkle:minimumSystemVersion><sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>"
sig=${APPCAST_SIG-$("${0:A:h:h}/ed-sign" "$key" "${@[-1]}/$zip")}
print -r -- "<rss xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\"><channel><item>$ver<enclosure url=\"$pre$zip\" length=\"$(stat -f %z "${@[-1]}/$zip")\" sparkle:edSignature=\"$sig\"/></item></channel></rss>" > "$out"
EOF
chmod +x "$STUBS"/* "$STUBS"/sparkle-bin/*
mkdir -p "$STUBS/path" "$STUBS/bin dir"
print '#!/bin/sh\necho stand-in' > "$STUBS/bin dir/EasyUnquarantine"
chmod +x "$STUBS/bin dir/EasyUnquarantine"
# `swift build` is stubbed on PATH (build.sh always compiles); `swift <script>` stays the real swift.
REAL_SWIFT=$(command -v swift)
print -r -- "#!/bin/zsh
if [[ \$1 == build ]]; then
    print -r -- \"swift \$*\" >> \"\$CALLS\"
    [[ -n \${SWIFT_STUB_RESOLVE:-} && -f Package.resolved ]] && print rewritten >> Package.resolved
    [[ \${@[-1]} == --show-bin-path ]] && print -r -- \"$STUBS/bin dir\"
    exit 0
fi
exec \"$REAL_SWIFT\" \"\$@\"" > "$STUBS/path/swift"
chmod +x "$STUBS/path/swift"

DEV='  1) 1111 "Apple Development: Test Person (AAAAAAAAAA)"'
ONE_ID="$DEV
  2) 2222 \"Developer ID Application: Test Person (BBBBBBBBBB)\""
TWO_IDS="$ONE_ID
  3) 3333 \"Developer ID Application: Other Team (CCCCCCCCCC)\""

# Fresh copy per test, so no state leaks between cases.
new_checkout() {
    CHECKOUT="$ROOT/checkout $1"
    rm -rf "$CHECKOUT"
    mkdir -p "$CHECKOUT"
    cp -R "$REPO/build.sh" "$REPO/VERSION" "$REPO/Info.plist" "$REPO/Resources" "$REPO/THIRD_PARTY_NOTICES.md" "$REPO/LICENSE" "$REPO/scripts" "$CHECKOUT/"
    print 1.0.0 > "$CHECKOUT/VERSION" # the expectations below name 1.0.0, whatever the repository's VERSION is
    CALLS=$CHECKOUT/calls.log
    : > "$CALLS"
}

# run <args…>: runs build.sh in $CHECKOUT with the stubs; output in $OUTPUT, status in $STATUS.
run() {
    OUTPUT=$(cd "$CHECKOUT" && env CALLS="$CALLS" PATH="$STUBS/path:$PATH" \
        EMBED_SPARKLE="$STUBS/embed-sparkle" SPARKLE_FRAMEWORK="/fw dir/Sparkle.framework" SPARKLE_BIN="$STUBS/sparkle-bin" \
        CODESIGN="$STUBS/codesign" NOTARYTOOL="$STUBS/notarytool" STAPLER="$STUBS/stapler" SPCTL="$STUBS/spctl" \
        "$@" ./build.sh ${=ARGS} 2>&1)
    STATUS=$?
}

check() { # check <description> <condition…>
    local what=$1; shift
    if "$@"; then
        (( PASSED++ ))
    else
        (( FAILED++ ))
        print -u2 "FAIL: $TEST: $what"
        print -u2 -- "$OUTPUT" | sed 's/^/    /' >&2
    fi
}
contains() { [[ $1 == *$2* ]] }
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$CHECKOUT/build/EasyUnquarantine.app/Contents/Info.plist" 2>/dev/null }

PUB=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq=
# A real throwaway pair for the appcast tests: build.sh checks that the private key matches SUPublicEDKey.
PAIR_PRIV=$("$ED25519" new)
PAIR_PUB=$("$ED25519" public "$PAIR_PRIV")
RELEASE_ENV=(SPARKLE_PUBLIC_KEY=$PUB CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7)
# A checkout with git history stamps its commit count; a release refuses a BUILD_NUMBER that differs.
RELEASE_GIT_ENV=(${RELEASE_ENV:#BUILD_NUMBER=*})

TEST="dev build stamps VERSION and the commit count"
new_checkout dev
(cd "$CHECKOUT" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm 1 \
    && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m 2)
ARGS="" run CODESIGN_IDENTITIES="$DEV"
check "exit 0" test $STATUS -eq 0
check "short version" test "$(plist CFBundleShortVersionString)" = 1.0.0
check "build number = 2 commits" test "$(plist CFBundleVersion)" = 2
check "minimum macOS 15.0" test "$(plist LSMinimumSystemVersion)" = 15.0
check "source commit stamped" test "$(plist EasyUnquarantineSourceCommit)" = "$(git -C "$CHECKOUT" rev-parse HEAD)"
check "signed with Apple Development, by hash" contains "$(<$CALLS)" "--sign 1111 "
check "Apple Development: hardened runtime" contains "$(<$CALLS)" "--options runtime --sign 1111 "
check "no Sparkle key in dev builds" test -z "$(plist SUPublicEDKey)"
check "German strings copied" test -f "$CHECKOUT/build/EasyUnquarantine.app/Contents/Resources/de.lproj/Localizable.strings"
# Finder's Get Info shows NSHumanReadableCopyright: German has its own.
DECOPY=$(plutil -extract NSHumanReadableCopyright raw -o - "$CHECKOUT/build/EasyUnquarantine.app/Contents/Resources/de.lproj/InfoPlist.strings" 2>/dev/null)
check "German copyright line in the bundle" test -n "$DECOPY" -a "$DECOPY" != "$(plist NSHumanReadableCopyright)"
check "icon copied" test -f "$CHECKOUT/build/EasyUnquarantine.app/Contents/Resources/AppIcon.icns"

TEST="dev build without identities signs ad hoc"
new_checkout adhoc
ARGS="" run CODESIGN_IDENTITIES="" BUILD_NUMBER=3
check "exit 0" test $STATUS -eq 0
check "ad-hoc signature" contains "$(<$CALLS)" "--sign - "
check "ad hoc: no hardened runtime (it would refuse the ad-hoc Sparkle framework)" test -z "$(grep -e '--options runtime' "$CALLS")"

TEST="missing git history fails clearly"
new_checkout nogit
ARGS="" run CODESIGN_IDENTITIES="" GIT_CEILING_DIRECTORIES="$ROOT"
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "set BUILD_NUMBER"

TEST="--require-notarization needs --release"
new_checkout notaryalone
ARGS="--require-notarization" run CODESIGN_IDENTITIES="" BUILD_NUMBER=1
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "needs --release"
check "nothing built" test ! -e "$CHECKOUT/build/EasyUnquarantine.app"

TEST="bad VERSION fails"
new_checkout badversion
echo 1.0 > "$CHECKOUT/VERSION"
ARGS="" run CODESIGN_IDENTITIES="" BUILD_NUMBER=1
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "MAJOR.MINOR.PATCH"
printf '1.0.\n0\n' > "$CHECKOUT/VERSION"
ARGS="" run CODESIGN_IDENTITIES="" BUILD_NUMBER=1
check "a VERSION split over lines refused" test $STATUS -ne 0
for bad in 01.0.0 1.01.0 1.0.0-beta v1.0.0 "1.0.0 "; do
    print -r -- "$bad" > "$CHECKOUT/VERSION"
    ARGS="" run CODESIGN_IDENTITIES="" BUILD_NUMBER=1
    check "$bad refused" test $STATUS -ne 0
done

TEST="the bundle follows VERSION"
new_checkout otherversion
echo 2.4.10 > "$CHECKOUT/VERSION"
ARGS="" run CODESIGN_IDENTITIES="" BUILD_NUMBER=5
check "exit 0" test $STATUS -eq 0
check "short version from the file" test "$(plist CFBundleShortVersionString)" = 2.4.10
check "build number" test "$(plist CFBundleVersion)" = 5

TEST="release picks the only Developer ID identity"
new_checkout one-id
ARGS="--release" run $RELEASE_ENV
check "exit 0" test $STATUS -eq 0
check "hardened runtime and timestamp" contains "$(<$CALLS)" "--options runtime --timestamp --sign Developer ID Application: Test Person (BBBBBBBBBB)"
check "strict verify" contains "$(<$CALLS)" "--verify --deep --strict"
check "Sparkle key stamped" test "$(plist SUPublicEDKey)" = $PUB
check "build number override" test "$(plist CFBundleVersion)" = 7
check "no zip without notarization" test ! -e "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"
check "summary says so" contains "$OUTPUT" "notarized: no, appcast: no"
check "warns about notarization" contains "$OUTPUT" "not notarized"
check "no notarytool call without credentials" test -z "$(grep notarytool "$CALLS")"

TEST="release refuses to guess between several identities"
new_checkout two-ids
ARGS="--release" run SPARKLE_PUBLIC_KEY=$PUB CODESIGN_IDENTITIES="$TWO_IDS" BUILD_NUMBER=1
check "exit 1" test $STATUS -ne 0
check "lists them" contains "$OUTPUT" "set DEVELOPER_ID to one of"
check "nothing signed" test ! -s "$CALLS"

TEST="DEVELOPER_ID selects one of several"
new_checkout named
ARGS="--release" run SPARKLE_PUBLIC_KEY=$PUB CODESIGN_IDENTITIES="$TWO_IDS" BUILD_NUMBER=1 \
    DEVELOPER_ID="Developer ID Application: Other Team (CCCCCCCCCC)"
check "exit 0" test $STATUS -eq 0
check "named identity used" contains "$(<$CALLS)" "--sign Developer ID Application: Other Team (CCCCCCCCCC)"

TEST="unknown DEVELOPER_ID fails"
new_checkout unknown
ARGS="--release" run SPARKLE_PUBLIC_KEY=$PUB CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=1 DEVELOPER_ID="Developer ID Application: Nobody"
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "is not a valid signing identity"

TEST="no Developer ID identity fails"
new_checkout none
ARGS="--release" run SPARKLE_PUBLIC_KEY=$PUB CODESIGN_IDENTITIES="$DEV" BUILD_NUMBER=1
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "no Developer ID Application identity"

TEST="missing Sparkle public key fails"
new_checkout nokey
ARGS="--release" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=1
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "Sparkle public key"

TEST="public key from sparkle_public_key"
new_checkout keyfile
FILEKEY=zyxwvutsrqponmlkjihgfedcbaZYXWVUTSRQPONML+/= # gitleaks:allow (fake fixture: a reversed alphabet)
echo "$FILEKEY" > "$CHECKOUT/sparkle_public_key"
ARGS="--release" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=1
check "untracked key file refused" test $STATUS -ne 0
check "says why" contains "$OUTPUT" "sparkle_public_key must be committed"
(cd "$CHECKOUT" && git init -q && git add -A && git commit -qm 1)
ARGS="--release" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=1
check "exit 0" test $STATUS -eq 0
check "key from file" test "$(plist SUPublicEDKey)" = $FILEKEY
echo "aaaa$FILEKEY" > "$CHECKOUT/sparkle_public_key"
ARGS="--release" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=1
check "edited key file refused" test $STATUS -ne 0
print -r -- "$FILEKEY" > "$ROOT/outside-key"
(cd "$CHECKOUT" && rm sparkle_public_key && ln -s "$ROOT/outside-key" sparkle_public_key && git add -A && git commit -qm link)
ARGS="--release" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=2
check "committed symlink key file refused" test $STATUS -ne 0
check "says it is a symlink" contains "$OUTPUT" "sparkle_public_key is a symlink"

TEST="--require-notarization without SPARKLE_PRIVATE_KEY fails before building"
new_checkout requirekey
mkdir -p "$CHECKOUT/build/release"; print old > "$CHECKOUT/build/release/EasyUnquarantine-old.zip"
ARGS="--release --require-notarization" run $RELEASE_ENV NOTARY_PROFILE=prof
check "previous release output removed" test ! -e "$CHECKOUT/build/release"
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "needs SPARKLE_PRIVATE_KEY"
check "nothing built" test ! -e "$CHECKOUT/build/EasyUnquarantine.app"

TEST="--require-notarization without credentials fails before packaging"
new_checkout require
ARGS="--release --require-notarization" run $RELEASE_ENV SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "notarization required"
check "no zip" test ! -e "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"

TEST="notarization accepted: staple, validate, assess, zip"
new_checkout accepted
ARGS="--release --require-notarization" run $RELEASE_ENV NOTARY_PROFILE=prof SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 0" test $STATUS -eq 0
check "submits with the profile and waits" contains "$(<$CALLS)" "--keychain-profile prof --wait"
check "staples" contains "$(<$CALLS)" "stapler staple"
check "validates" contains "$(<$CALLS)" "stapler validate"
check "Gatekeeper assessment" contains "$(<$CALLS)" "spctl --assess --type execute"
at() { grep -n -m1 -F -- "$1" "$CALLS" | cut -d: -f1 }
check "order: submit, then staple, then validate, then assess" test "$(at 'notarytool submit')" -lt "$(at 'stapler staple')" \
    -a "$(at 'stapler staple')" -lt "$(at 'stapler validate')" -a "$(at 'stapler validate')" -lt "$(at 'spctl --assess')"
check "zip written" test -f "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"
check "submission zip removed" test ! -e "$CHECKOUT/build/release/notary-submission.zip"
check "reports notarized" contains "$OUTPUT" "notarized: yes"

TEST="API key credentials are passed to notarytool"
new_checkout apikey
ARGS="--release" run $RELEASE_ENV NOTARY_KEY=/k.p8 NOTARY_KEY_ID=KID NOTARY_ISSUER=ISS
check "exit 0" test $STATUS -eq 0
check "key arguments" contains "$(<$CALLS)" "--key /k.p8 --key-id KID --issuer ISS"

TEST="notarization rejected fails, prints the log, leaves no zip"
new_checkout invalid
ARGS="--release" run $RELEASE_ENV NOTARY_PROFILE=prof STUB_STATUS=Invalid
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "status 'Invalid'"
check "fetches the log" contains "$OUTPUT" "stub notary log"
check "no zip" test ! -e "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"
check "not stapled" test -z "$(grep stapler "$CALLS")"

TEST="notarytool failure fails"
new_checkout submitfail
ARGS="--release" run $RELEASE_ENV NOTARY_PROFILE=prof STUB_SUBMIT_FAIL=1
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "notarytool submit failed"
check "no zip" test ! -e "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"

TEST="stapling failure fails"
new_checkout staplefail
ARGS="--release" run $RELEASE_ENV NOTARY_PROFILE=prof STUB_STAPLE_FAIL=1
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "stapling failed"
check "no zip" test ! -e "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"

TEST="Gatekeeper rejection after notarization fails"
new_checkout spctlfail
ARGS="--release" run $RELEASE_ENV NOTARY_PROFILE=prof STUB_SPCTL_EXIT=3
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "Gatekeeper rejects"
check "no zip" test ! -e "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"

TEST="a malformed public key is refused"
new_checkout badkey
ARGS="--release" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=1 SPARKLE_PUBLIC_KEY=testpublickey
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "44 characters of base64"
check "nothing built" test ! -e "$CHECKOUT/build"

TEST="release build: feed, notices, Sparkle signed before the app"
new_checkout sparkle
ARGS="--release" run $RELEASE_ENV
check "exit 0" test $STATUS -eq 0
check "default feed" test "$(plist SUFeedURL)" = https://github.com/S4kr0s/EasyUnquarantine/releases/latest/download/appcast.xml
check "no local networking" test -z "$(plist NSAppTransportSecurity)"
check "notices bundled in English" cmp -s "$REPO/THIRD_PARTY_NOTICES.md" "$CHECKOUT/build/EasyUnquarantine.app/Contents/Resources/en.lproj/THIRD_PARTY_NOTICES.md"
check "notices bundled in German" grep -q '^# Hinweise zu Drittanbietern' "$CHECKOUT/build/EasyUnquarantine.app/Contents/Resources/de.lproj/THIRD_PARTY_NOTICES.md"
check "no top-level notices, which would win over the localized ones" test ! -e "$CHECKOUT/build/EasyUnquarantine.app/Contents/Resources/THIRD_PARTY_NOTICES.md"
check "German notices carry the same license texts" test "$(sed -n '/^```text/,$p' "$REPO/Resources/de.lproj/THIRD_PARTY_NOTICES.md")" = "$(sed -n '/^```text/,$p' "$REPO/THIRD_PARTY_NOTICES.md")"
check "license bundled" cmp -s "$REPO/LICENSE" "$CHECKOUT/build/EasyUnquarantine.app/Contents/Resources/LICENSE"
check "embeds with the Developer ID and a timestamp" contains "$(<$CALLS)" "embed build/EasyUnquarantine.app --sign Developer ID Application: Test Person (BBBBBBBBBB) --timestamp --framework /fw dir/Sparkle.framework"
check "embed before the app signature" test "$(grep -n -m1 '^embed' "$CALLS" | cut -d: -f1)" -lt "$(grep -n -m1 '^codesign' "$CALLS" | cut -d: -f1)"

TEST="release feed override must be https"
new_checkout feedhttp
ARGS="--release" run $RELEASE_ENV SPARKLE_FEED_URL=http://example.com/appcast.xml
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "https feed"
new_checkout feedhttps
ARGS="--release" run $RELEASE_ENV SPARKLE_FEED_URL=https://updates.example.com/appcast.xml
check "https override used" test "$(plist SUFeedURL)" = https://updates.example.com/appcast.xml

TEST="ALLOW_LOCAL_FEED and VERSION_OVERRIDE are refused for release builds"
new_checkout localrelease
ARGS="--release" run $RELEASE_ENV ALLOW_LOCAL_FEED=1
check "ALLOW_LOCAL_FEED exit 1" test $STATUS -ne 0
ARGS="--release" run $RELEASE_ENV VERSION_OVERRIDE=1.0.1
check "VERSION_OVERRIDE exit 1" test $STATUS -ne 0
check "nothing built" test ! -e "$CHECKOUT/build"

TEST="a release from a shallow clone is refused"
new_checkout relshallow
(cd "$CHECKOUT" && git init -q && git add -A && git commit -qm 1 && git rev-parse HEAD > .git/shallow)
ARGS="--release" run SPARKLE_PUBLIC_KEY=$PUB CODESIGN_IDENTITIES="$ONE_ID"
check "exit 1" test $STATUS -ne 0
check "says why" contains "$OUTPUT" "this is a shallow clone"
check "nothing built" test ! -e "$CHECKOUT/build"
ARGS="--release" run SPARKLE_PUBLIC_KEY=$PUB CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=1
check "BUILD_NUMBER does not get past it" contains "$OUTPUT" "this is a shallow clone"

TEST="a release's build number is the commit count"
new_checkout relcount
(cd "$CHECKOUT" && git init -q && git add -A && git commit -qm 1 && git commit -q --allow-empty -m 2)
ARGS="--release" run $RELEASE_ENV
check "BUILD_NUMBER other than the count refused" test $STATUS -ne 0
check "says why" contains "$OUTPUT" "BUILD_NUMBER 7 is not the commit count 2"
check "nothing built" test ! -e "$CHECKOUT/build/EasyUnquarantine.app"
new_checkout relcount2
(cd "$CHECKOUT" && git init -q && git add -A && git commit -qm 1 && git commit -q --allow-empty -m 2)
ARGS="--release" run $RELEASE_ENV BUILD_NUMBER=2
check "BUILD_NUMBER equal to the count is fine" test $STATUS -eq 0
check "build number = 2 commits" test "$(plist CFBundleVersion)" = 2

TEST="dev build: no feed, Sparkle embedded ad hoc"
new_checkout devsparkle
ARGS="" run CODESIGN_IDENTITIES="" BUILD_NUMBER=3
check "exit 0" test $STATUS -eq 0
check "no feed" test -z "$(plist SUFeedURL)"
check "no key" test -z "$(plist SUPublicEDKey)"
check "embeds ad hoc without timestamp" contains "$(<$CALLS)" "embed build/EasyUnquarantine.app --sign - --framework /fw dir/Sparkle.framework"

TEST="dev build: local update test feed"
new_checkout devfeed
ARGS="" run CODESIGN_IDENTITIES="$DEV" BUILD_NUMBER=3 SPARKLE_PUBLIC_KEY=$PUB SPARKLE_FEED_URL=http://127.0.0.1:8123/appcast.xml ALLOW_LOCAL_FEED=1 VERSION_OVERRIDE=1.0.1
check "exit 0" test $STATUS -eq 0
check "local feed" test "$(plist SUFeedURL)" = http://127.0.0.1:8123/appcast.xml
check "local networking allowed" test "$(plist NSAppTransportSecurity:NSAllowsLocalNetworking)" = true
check "version override" test "$(plist CFBundleShortVersionString)" = 1.0.1
new_checkout devfeednoallow
ARGS="" run CODESIGN_IDENTITIES="$DEV" BUILD_NUMBER=3 SPARKLE_PUBLIC_KEY=$PUB SPARKLE_FEED_URL=http://127.0.0.1:8123/appcast.xml
check "http without ALLOW_LOCAL_FEED exit 1" test $STATUS -ne 0
ARGS="" run CODESIGN_IDENTITIES="$DEV" BUILD_NUMBER=3 SPARKLE_PUBLIC_KEY=$PUB SPARKLE_FEED_URL=http://example.com/a.xml ALLOW_LOCAL_FEED=1
check "non-loopback http exit 1" test $STATUS -ne 0
ARGS="" run CODESIGN_IDENTITIES="$DEV" BUILD_NUMBER=3 SPARKLE_FEED_URL=https://example.com/a.xml
check "feed without key exit 1" test $STATUS -ne 0

TEST="appcast from the private key on stdin"
new_checkout appcast
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 0" test $STATUS -eq 0
check "appcast written" test -s "$CHECKOUT/build/release/appcast.xml"
check "key on stdin" contains "$(<$CALLS)" "stdin $PAIR_PRIV"
check "key not in arguments" test -z "$(grep "^generate_appcast.*$PAIR_PRIV" "$CALLS")"
check "download prefix" contains "$(<$CALLS)" "--download-url-prefix https://github.com/S4kr0s/EasyUnquarantine/releases/download/v1.0.0/"
check "only the zip" contains "$(<$CALLS)" "archives EasyUnquarantine-1.0.0.zip"
check "summary" contains "$OUTPUT" "appcast: yes"

TEST="a private key from another pair is refused before building"
new_checkout keymismatch
ARGS="--release" run NOTARY_PROFILE=prof $RELEASE_ENV SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "does not belong to the public key"
check "nothing built" test ! -e "$CHECKOUT/build/EasyUnquarantine.app"
ARGS="--release" run NOTARY_PROFILE=prof $RELEASE_ENV SPARKLE_PRIVATE_KEY=notakey
check "garbage key exit 1" test $STATUS -ne 0
# Legacy 96-byte keys: the public-key suffix alone proves nothing; the signing material must match too.
STRANGER_PRIV=$("$ED25519" new)
legacy() { { print -rn -- "$1" | base64 -D; head -c 32 /dev/zero; print -rn -- "$PAIR_PUB" | base64 -D; } | base64 }
new_checkout legacykey
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$(legacy "$PAIR_PRIV")
check "matching legacy key accepted" test $STATUS -eq 0
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$(legacy "$STRANGER_PRIV")
check "legacy key with the right suffix but other signing material refused" contains "$OUTPUT" "does not belong to the public key"

TEST="a failed release rebuild leaves nothing publishable"
new_checkout rebuild
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "first build has an appcast" test -s "$CHECKOUT/build/release/appcast.xml"
ARGS="--release" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=8 SPARKLE_PUBLIC_KEY=bad
check "rebuild exit 1" test $STATUS -ne 0
check "no old zip" test ! -e "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"
check "no old appcast" test ! -e "$CHECKOUT/build/release/appcast.xml"

TEST="an appcast without a signature on the enclosure is not kept"
new_checkout appcastnosig
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV APPCAST_SIG=""
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "no EdDSA signature"
check "no appcast" test ! -e "$CHECKOUT/build/release/appcast.xml"

TEST="an appcast signed by another key is not kept"
new_checkout appcastotherkey
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV APPCAST_SIG=2ZBAMa2r/GW+3CWDsRYufPkSLBU7GjBautGMmpxr6qNBlp7jdFGfwXuAmVKgnX8vpL5ro1yKGUeSorHqsIiXBQ==
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "does not verify against SUPublicEDKey"
check "no appcast" test ! -e "$CHECKOUT/build/release/appcast.xml"

TEST="an appcast with another build number is not kept"
new_checkout appcastbuild
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV APPCAST_BUILD=1
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "build 7 as sparkle:version"
check "no appcast" test ! -e "$CHECKOUT/build/release/appcast.xml"

TEST="an appcast that asks for a newer macOS than the app's is not kept"
new_checkout appcastminos
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV APPCAST_MINOS=999.0
check "exit 1" test $STATUS -ne 0
check "message" contains "$OUTPUT" "requires macOS 999.0, not the app's minimum 15.0"
check "no appcast" test ! -e "$CHECKOUT/build/release/appcast.xml"

TEST="a release build always compiles; no prebuilt binary is packaged"
new_checkout compiles
print '#!/bin/sh\necho stale' > "$ROOT/stale-binary"
ARGS="--release" run $RELEASE_ENV EASYUNQUARANTINE_PREBUILT_BINARY="$ROOT/stale-binary"
check "exit 0" test $STATUS -eq 0
check "swift build ran with the committed lockfile" contains "$(<$CALLS)" "swift build -c release --arch arm64 --force-resolved-versions --product EasyUnquarantine"
check "packaged the compiled binary" cmp -s "$STUBS/bin dir/EasyUnquarantine" "$CHECKOUT/build/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine"

TEST="a release build refuses a checkout with uncommitted changes"
new_checkout dirty
print -l calls.log build/ > "$CHECKOUT/.gitignore"
(cd "$CHECKOUT" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm 1)
ARGS="--release" run $RELEASE_GIT_ENV
check "clean checkout builds" test $STATUS -eq 0
print "// edit" >> "$CHECKOUT/Info.plist"
ARGS="--release" run $RELEASE_GIT_ENV
check "modified file: exit 1" test $STATUS -ne 0
check "modified file: message" contains "$OUTPUT" "need a clean checkout"
git -C "$CHECKOUT" checkout -q Info.plist
print "let x = 1" > "$CHECKOUT/Extra.swift"
ARGS="--release" run $RELEASE_GIT_ENV
check "untracked file: exit 1" test $STATUS -ne 0
check "untracked file: message" contains "$OUTPUT" "need a clean checkout"
rm "$CHECKOUT/Extra.swift"
print "Extra.swift" >> "$CHECKOUT/.git/info/exclude"
print '"x" = "y";' > "$CHECKOUT/Resources/de.lproj/Extra.strings"
print "Extra.strings" >> "$CHECKOUT/.git/info/exclude"
ARGS="--release" run $RELEASE_GIT_ENV
check "ignored file in Resources: exit 1" test $STATUS -ne 0
check "ignored file in Resources: message" contains "$OUTPUT" "need a clean checkout"
rm "$CHECKOUT/Resources/de.lproj/Extra.strings"
mkdir -p "$CHECKOUT/Sources/EasyUnquarantine"; print "let x = 1" > "$CHECKOUT/Sources/EasyUnquarantine/Extra.swift"
ARGS="--release" run $RELEASE_GIT_ENV
check "ignored file in Sources: exit 1" test $STATUS -ne 0
rm -r "$CHECKOUT/Sources"
ARGS="--release" run $RELEASE_GIT_ENV
check "clean again builds" test $STATUS -eq 0
print '{ "pins" : [ ], "version" : 3 }' > "$CHECKOUT/Package.resolved"
git -C "$CHECKOUT" add Package.resolved; git -C "$CHECKOUT" -c user.name=t -c user.email=t@t commit -qm lockfile
ARGS="--release" run $RELEASE_GIT_ENV SWIFT_STUB_RESOLVE=1
check "rewritten lockfile: exit 1" test $STATUS -ne 0
check "rewritten lockfile: message" contains "$OUTPUT" "changed Package.resolved"
git -C "$CHECKOUT" checkout -q Package.resolved
git -C "$CHECKOUT" config status.showUntrackedFiles no
mkdir -p "$CHECKOUT/Sources/EasyUnquarantine"; print "let x = 1" > "$CHECKOUT/Sources/EasyUnquarantine/Extra.swift"
ARGS="--release" run $RELEASE_GIT_ENV
check "untracked file hidden by status.showUntrackedFiles=no: exit 1" test $STATUS -ne 0
rm -r "$CHECKOUT/Sources"; git -C "$CHECKOUT" config --unset status.showUntrackedFiles
DEP=$CHECKOUT/.build/checkouts/EasyKit
print .build/ >> "$CHECKOUT/.gitignore"; git -C "$CHECKOUT" add .gitignore
mkdir -p "$DEP"; git -C "$DEP" init -q; print "let k = 1" > "$DEP/Kit.swift"
git -C "$DEP" add -A; git -C "$DEP" -c user.name=t -c user.email=t@t commit -qm kit
print -r -- "{ \"pins\" : [ { \"identity\" : \"easykit\", \"state\" : { \"revision\" : \"$(git -C "$DEP" rev-parse HEAD)\", \"version\" : \"1.0.0\" } } ], \"version\" : 3 }" > "$CHECKOUT/Package.resolved"
git -C "$CHECKOUT" add Package.resolved; git -C "$CHECKOUT" -c user.name=t -c user.email=t@t commit -qm pins
ARGS="--release" run $RELEASE_GIT_ENV
check "pinned, clean dependency checkout: exit 0" test $STATUS -eq 0
print "let k = 2" > "$DEP/Kit.swift"
ARGS="--release" run $RELEASE_GIT_ENV
check "edited dependency checkout: exit 1" test $STATUS -ne 0
check "edited dependency checkout: message" contains "$OUTPUT" "EasyKit has local changes"
git -C "$DEP" checkout -q Kit.swift; print "let x = 1" > "$DEP/New.swift"
ARGS="--release" run $RELEASE_GIT_ENV
check "untracked file in a dependency checkout: exit 1" test $STATUS -ne 0
rm "$DEP/New.swift"
print "Local.swift" >> "$DEP/.git/info/exclude"; print "let y = 1" > "$DEP/Local.swift"
ARGS="--release" run $RELEASE_GIT_ENV
check "ignored file in a dependency checkout: exit 1" test $STATUS -ne 0
rm "$DEP/Local.swift"
mv "$DEP" "$ROOT/elsewhere-kit"; ln -s "$ROOT/elsewhere-kit" "$DEP"
ARGS="--release" run $RELEASE_GIT_ENV
check "symlinked dependency checkout: exit 1" test $STATUS -ne 0
check "symlinked dependency checkout: message" contains "$OUTPUT" "is not a plain folder"
ARGS="--release" run $RELEASE_GIT_ENV SWIFTPM_BUILD_DIR="$ROOT/elsewhere-build"
check "release with another SwiftPM build folder: exit 1" test $STATUS -ne 0
check "release with another SwiftPM build folder: message" contains "$OUTPUT" "unset SWIFTPM_BUILD_DIR"
rm "$DEP"; mv "$ROOT/elsewhere-kit" "$DEP"
for flag in --assume-unchanged --skip-worktree; do
    git -C "$DEP" update-index $flag Kit.swift; print "let k = 3" > "$DEP/Kit.swift"
    ARGS="--release" run $RELEASE_GIT_ENV
    check "dependency edit hidden by $flag: exit 1" test $STATUS -ne 0
    check "dependency edit hidden by $flag: message" contains "$OUTPUT" "hidden by assume-unchanged or skip-worktree"
    git -C "$DEP" update-index ${flag/--/--no-} Kit.swift; git -C "$DEP" checkout -q Kit.swift
done
git -C "$DEP" -c user.name=t -c user.email=t@t commit -q --allow-empty -m moved
ARGS="--release" run $RELEASE_GIT_ENV
check "dependency checkout at another revision: exit 1" test $STATUS -ne 0
check "dependency checkout at another revision: message" contains "$OUTPUT" "not a revision Package.resolved pins"
rm -rf "$CHECKOUT/.build/checkouts"
for flag in --assume-unchanged --skip-worktree; do
    git -C "$CHECKOUT" update-index $flag Info.plist
    ARGS="--release" run $RELEASE_GIT_ENV
    check "$flag file: exit 1" test $STATUS -ne 0
    check "$flag file: message" contains "$OUTPUT" "assume-unchanged or skip-worktree"
    git -C "$CHECKOUT" update-index ${flag/--/--no-} Info.plist
done
ARGS="" run CODESIGN_IDENTITIES="$DEV"
check "dev builds don't care" test $STATUS -eq 0

TEST="the key check runs after the build, when Sparkle's tools exist"
new_checkout keyorder
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 0" test $STATUS -eq 0
check "sign_update ran" contains "$(<$CALLS)" "sign_update --ed-key-file - -p"
check "not before the build" test -z "$(grep 'sign_update before the build' "$CALLS")"

TEST="dev build on a Mac with only a Developer ID signs with it"
new_checkout devonlyid
ARGS="" run CODESIGN_IDENTITIES='  1) 2222 "Developer ID Application: Test Person (BBBBBBBBBB)"' BUILD_NUMBER=3
check "exit 0" test $STATUS -eq 0
check "Developer ID used, by hash" contains "$(<$CALLS)" "--sign 2222 "
check "not ad hoc" test -z "$(grep -- '--sign - ' "$CALLS")"
new_checkout devboth
ARGS="" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=3
check "Apple Development preferred" contains "$(<$CALLS)" "--sign 1111 "

TEST="no private key: no appcast, warning"
new_checkout noappcast
ARGS="--release" run $RELEASE_ENV NOTARY_PROFILE=prof
check "exit 0" test $STATUS -eq 0
check "no appcast" test ! -e "$CHECKOUT/build/release/appcast.xml"
check "warning" contains "$OUTPUT" "SPARKLE_PRIVATE_KEY is not set"

TEST="--install is refused for release builds"
new_checkout install
ARGS="--release --install" run $RELEASE_ENV
check "exit 1" test $STATUS -ne 0
check "nothing built" test ! -e "$CHECKOUT/build"

TEST="EasyKit's real embed-sparkle.sh at build.sh's default path, real Sparkle, real codesign (ad hoc)"
# Needs `swift build` first (CI order), which fetches EasyKit and Sparkle into .build.
EMBED=$REPO/.build/checkouts/EasyKit/Scripts/embed-sparkle.sh
FW=$REPO/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework
check "EasyKit's embed-sparkle.sh is where build.sh looks" test -x "$EMBED"
check "Sparkle's framework artifact exists" test -d "$FW"
new_checkout realembed
mkdir -p "$CHECKOUT/.build/checkouts/EasyKit/Scripts"; cp "$EMBED" "$CHECKOUT/.build/checkouts/EasyKit/Scripts/"
# embed-sparkle.sh adds an rpath with install_name_tool, so the stand-in binary must be a real Mach-O here.
cp "$STUBS/bin dir/EasyUnquarantine" "$STUBS/stand-in"
print 'int main(void) { return 0; }' | clang -x c -arch arm64 -Wl,-headerpad_max_install_names -o "$STUBS/bin dir/EasyUnquarantine" -
# SwiftPM puts Sparkle.framework next to the binary; build.sh's default must find it there.
ditto "$FW" "$STUBS/bin dir/Sparkle.framework"
ARGS="" run CODESIGN_IDENTITIES="" BUILD_NUMBER=1 EMBED_SPARKLE="" CODESIGN="" SPARKLE_FRAMEWORK=""
APPDIR=$CHECKOUT/build/EasyUnquarantine.app
check "exit 0" test $STATUS -eq 0
check "Sparkle.framework embedded" test -d "$APPDIR/Contents/Frameworks/Sparkle.framework"
check "bundle verifies deep and strict" codesign --verify --deep --strict "$APPDIR"
for nested in Versions/B/XPCServices/Installer.xpc Versions/B/XPCServices/Downloader.xpc Versions/B/Autoupdate Versions/B/Updater.app; do
    check "signed: $nested" codesign --verify --strict "$APPDIR/Contents/Frameworks/Sparkle.framework/$nested"
done
cp "$STUBS/stand-in" "$STUBS/bin dir/EasyUnquarantine"
rm -rf "$STUBS/bin dir/Sparkle.framework"

TEST="Sparkle's real generate_appcast writes an appcast check-appcast.sh accepts"
SPARKLE_TOOLS=$REPO/.build/artifacts/sparkle/Sparkle/bin
check "Sparkle's tools exist" test -x "$SPARKLE_TOOLS/generate_appcast"
new_checkout realappcast
ARGS="--release" run NOTARY_PROFILE=prof CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV SPARKLE_BIN="$SPARKLE_TOOLS"
check "exit 0" test $STATUS -eq 0
check "appcast written" test -s "$CHECKOUT/build/release/appcast.xml"
check "appcast names build 7" grep -q '<sparkle:version>7</sparkle:version>' "$CHECKOUT/build/release/appcast.xml"

TEST="plain --release without notary credentials leaves no zip or appcast, not even stale ones"
new_checkout nonotary
mkdir -p "$CHECKOUT/build/release"
print stale > "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"; print stale > "$CHECKOUT/build/release/appcast.xml"
ARGS="--release" run CODESIGN_IDENTITIES="$ONE_ID" BUILD_NUMBER=7 SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 0" test $STATUS -eq 0
check "no zip" test ! -e "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip"
check "no appcast" test ! -e "$CHECKOUT/build/release/appcast.xml"
check "says so" contains "$OUTPUT" "notarized: no, appcast: no"
check "signed app kept for inspection" test -x "$CHECKOUT/build/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine"
check "no notarytool call" test -z "$(grep notarytool "$CALLS")"

TEST="the private key reaches no child process through the environment"
new_checkout keyenv
ARGS="--release" run $RELEASE_ENV NOTARY_PROFILE=prof SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 0" test $STATUS -eq 0
check "embed-sparkle (EasyKit's script) does not inherit SPARKLE_PRIVATE_KEY" test -z "$(grep LEAK "$CALLS")"
check "the appcast is still signed" test -f "$CHECKOUT/build/release/appcast.xml"

TEST="a symlinked build folder: a release refuses it and deletes nothing behind it"
new_checkout buildlink
SHARED=$ROOT/shared-output; mkdir -p "$SHARED/release"; print keep > "$SHARED/release/other.zip"
rm -rf "$CHECKOUT/build"; ln -s "$SHARED" "$CHECKOUT/build"
ARGS="--release" run $RELEASE_ENV NOTARY_PROFILE=prof SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit non-zero" test $STATUS -ne 0
check "says why" contains "$OUTPUT" "build is a symlink"
check "the linked folder's release subtree is untouched" test "$(<$SHARED/release/other.zip)" = keep

TEST="the notary key (NOTARY_KEY_P8) is on disk only while notarytool runs"
new_checkout notarykey
ARGS="--release --require-notarization" run $RELEASE_ENV NOTARY_KEY_P8=P8SECRET NOTARY_KEY_ID=KID NOTARY_ISSUER=ISS SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 0" test $STATUS -eq 0
check "embed-sparkle inherits no NOTARY_KEY_P8" test -z "$(grep 'LEAK: embed-sparkle got NOTARY_KEY_P8' "$CALLS")"
keyline=$(grep -m1 '^keyfile ' "$CALLS")
check "notarytool gets a key file with the key, readable only by its owner" test "${keyline#keyfile * }" = "mode 600 P8SECRET"
keypath=${${keyline#keyfile }%% *}
check "the key file is gone after the build" test -n "$keypath" -a ! -e "$keypath"
check "key id and issuer passed" contains "$(<$CALLS)" "--key-id KID --issuer ISS"

TEST="the release bundle carries the Quick Action and the stamped versions"
new_checkout releasebundle
(cd "$CHECKOUT" && git init -q && git add -A && git commit -qm 1)
ARGS="--release" run $RELEASE_ENV BUILD_NUMBER=1 NOTARY_PROFILE=prof SPARKLE_PUBLIC_KEY=$PAIR_PUB SPARKLE_PRIVATE_KEY=$PAIR_PRIV
check "exit 0" test $STATUS -eq 0
check "Quick Action template" test -f "$CHECKOUT/build/EasyUnquarantine.app/Contents/Resources/Remove Quarantine.workflow/Contents/document.wflow"
check "short version from VERSION" test "$(plist CFBundleShortVersionString)" = "$(<$CHECKOUT/VERSION)"
check "SUFeedURL read back" test "$(plist SUFeedURL)" = https://github.com/S4kr0s/EasyUnquarantine/releases/latest/download/appcast.xml
check "SUPublicEDKey read back" test "$(plist SUPublicEDKey)" = $PAIR_PUB
ZIPPED=$(unzip -p "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip" EasyUnquarantine.app/Contents/Info.plist | plutil -extract CFBundleVersion raw -o - - 2>/dev/null)
check "the zip holds the stamped build (the commit count)" test "$ZIPPED" = 1
ZIPPED=$(unzip -p "$CHECKOUT/build/release/EasyUnquarantine-1.0.0.zip" EasyUnquarantine.app/Contents/Info.plist | plutil -extract EasyUnquarantineSourceCommit raw -o - - 2>/dev/null)
check "the zip holds the source commit" test "$ZIPPED" = "$(git -C "$CHECKOUT" rev-parse HEAD)"

print "build.sh release cases: $PASSED passed, $FAILED failed"
# PASSED and FAILED keep counting through part 2.

# --- 2. Release scripts and workflows -------------------------------------------
new_checkout() {
    CHECKOUT="$ROOT/checkout $1"
    mkdir -p "$CHECKOUT"
    cp -R "$REPO/scripts" "$CHECKOUT/"
    print 2.3.4 > "$CHECKOUT/VERSION"
    cat > "$CHECKOUT/CHANGELOG.md" <<'MD'
# Changelog

## [Unreleased]
- not yet

## [2.3.4] - 2026-12-01

### Fixed
- The thing.

## [2.3.3] - 2026-11-01
- Older.
MD
}
run() { OUTPUT=$(cd "$CHECKOUT" && "$@" 2>&1); STATUS=$? }
check() {
    local what=$1; shift
    if "$@"; then (( PASSED++ )); else (( FAILED++ )); print -u2 "FAIL: $what"; print -u2 -- "$OUTPUT" | sed 's/^/    /' >&2; fi
}
contains() { [[ $1 == *$2* ]] }
# Stand-ins for Gatekeeper: notarized unless a test says otherwise.
STUBS=$ROOT/stubs
mkdir -p "$STUBS"
print -r -- '#!/bin/zsh
exit ${STAPLE_RC:-0}' > "$STUBS/stapler"
print -r -- '#!/bin/zsh
print -u2 -r -- "$@: accepted"
print -u2 -r -- "source=${SPCTL_SOURCE:-Notarized Developer ID}"' > "$STUBS/spctl"
chmod +x "$STUBS"/*
export STAPLER=$STUBS/stapler SPCTL=$STUBS/spctl
# gh stand-in: logs its arguments (and the notes file) to $GH_LOG. `gh api …/releases` prints the
# published release tags listed in $GH_RELEASES (one per line) or fails with GH_API_RC; `gh api
# …/commits/refs/tags/<tag>` resolves the tag in $GITHUB_GIT, the bare repo standing in for github.com.
mkdir -p "$STUBS/ghpath"
print -r -- '#!/bin/zsh
print -r -- "gh $*${GH_HOST:+ [GH_HOST=$GH_HOST]}${GH_REPO:+ [GH_REPO=$GH_REPO]}" >> "$GH_LOG"
if [[ $1 == api ]]; then
    # By release id (the draft this run created): PATCH publishes it (fails with GH_EDIT_RC), DELETE deletes it.
    [[ $* == *"-X PATCH repos/"*/releases/<->* ]] && exit ${GH_EDIT_RC:-0}
    [[ $* == *"-X DELETE repos/"*/releases/<->* ]] && exit 0
    # GET of a release by id: GH_PUBLISHED_ANYWAY says the failed PATCH did publish it.
    [[ $* == *" repos/"*/releases/<->" --jq .draft"* ]] && { [[ -n ${GH_PUBLISHED_ANYWAY:-} ]] && print false || print true; exit 0 }
    p=${${(M)@:#repos/*}[1]}
    case $p in
        */commits/refs/tags/*) t=${p##*/commits/refs/tags/}
            if [[ -n ${GH_TAG_MOVES_TO:-} ]] && (( $(grep -c -F "commits/refs/tags/$t" "$GH_LOG") > 1 )); then print $GH_TAG_MOVES_TO; exit 0; fi
            git -C "$GITHUB_GIT" rev-parse -q --verify "refs/tags/${p##*/commits/refs/tags/}^{commit}" || exit 1 ;;
        */releases) [[ -n ${GH_API_RC:-} ]] && exit $GH_API_RC; cat "$GH_RELEASES" 2>/dev/null ;;
        *) exit 1 ;;
    esac
    exit 0
fi
if [[ $1 == release && $2 == create ]]; then
    [[ -n ${GH_CANCEL_AFTER_CREATE:-} ]] && kill -TERM $PPID
    for (( i = 1; i <= $#; i++ )); do [[ ${@[i]} == --title ]] && print -r -- "${@[i+1]}" > "$GH_LOG.title"; done
fi
# view: before this run creates its draft, GH_DRAFT_BEFORE says whether someone else has one; after it,
# GH_IS_DRAFT (default true), titled as created (release id 42) unless GH_DRAFT_NAME says another draft
# (id 99) replaced it.
if [[ $1 == release && $2 == view ]]; then
    if grep -q "release create" "$GH_LOG"; then
        draft=${GH_IS_DRAFT:-true} name=${GH_DRAFT_NAME:-$(<$GH_LOG.title)}
    else
        draft=${GH_DRAFT_BEFORE:-false} name="Maintainer notes"
    fi
    [[ $name == $(<$GH_LOG.title 2>/dev/null) ]] && id=42 || id=99
    [[ $* == *"--jq .isDraft"* ]] && print -r -- $draft || print -r -- "$draft https://api.github.com/repos/S4kr0s/EasyUnquarantine/releases/$id $name"
    exit 0
fi
for (( i = 1; i <= $#; i++ )); do [[ ${@[i]} == --notes-file ]] && cat "${@[i+1]}" >> "$GH_LOG"; done
exit ${GH_RC:-0}' > "$STUBS/ghpath/gh"
chmod +x "$STUBS/ghpath/gh"
export PATH="$STUBS/ghpath:$PATH" GH_LOG=$ROOT/gh.log GH_RELEASES=$ROOT/releases.txt GITHUB_GIT=$ROOT/github.git

new_checkout a
run scripts/release-notes.sh 2.3.4
check "notes: only that section" test "$OUTPUT" = $'### Fixed\n- The thing.'
run scripts/release-notes.sh 2.3.3
check "notes: last section" test "$OUTPUT" = "- Older."
cp "$CHECKOUT/CHANGELOG.md" "$ROOT/changelog.bak"
print -r -- $'# Changelog\n\n## [2.3.4]draft\n- Not yet.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: '## [2.3.4]draft' is not 2.3.4's heading" test -z "$OUTPUT"
run scripts/release-check.sh v2.3.4
check "check: refuses a draft heading as the notes" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [Unreleased]\nUse this form:\n```markdown\n## [2.3.4]\n- Example.\n```\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a heading in a fenced example is not 2.3.4's section" test -z "$OUTPUT"
run scripts/release-check.sh v2.3.4
check "check: refuses notes that are only a fenced example" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [Unreleased]\n````markdown\n```\n## [2.3.4]\n- Example.\n```\n````\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a heading inside a nested fence is not 2.3.4's section" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [Unreleased]\n````markdown\n````~~~\n## [2.3.4]\n- Example.\n````\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: backticks followed by tildes don't close a fence" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [2.3.4]\n- Run:\n```\nmake\n```\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a closing fence example is kept" test "$OUTPUT" = $'- Run:\n```\nmake\n```'
print -r -- $'# Changelog\n\n## [2.3.4]\n```\nmake\n```\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a section that is only a fence counts" test "$OUTPUT" = $'```\nmake\n```'
print -r -- $'# Changelog\n\n## [2.3.4]\n- Real.\n```\n## [9.9.9]\n```\n- After.\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a fenced heading inside the section stays in it" test "$OUTPUT" = $'- Real.\n```\n## [9.9.9]\n```\n- After.'
print -r -- $'# Changelog\n\n## [Unreleased]\n```\n    ```\n## [2.3.4]\n- Example.\n```\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a fence indented 4 spaces doesn't close a fence" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n<!--\n## [2.3.4]\n- Draft.\n-->\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a heading in an HTML comment is not 2.3.4's section" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [2.3.4]\n- Real. <!-- note -->\n<!-- hidden\n```\n-->\n- After.\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a closed comment and a fence inside a comment end nothing" test "$OUTPUT" = $'- Real. <!-- note -->\n<!-- hidden\n```\n-->\n- After.'
print -r -- $'# Changelog\n\n## [2.3.5]\n- Type `<!--` to start a comment.\n\n## [2.3.4]\n- Real.\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: an inline <!-- hides no later section" test "$OUTPUT" = "- Real."
print -r -- $'# Changelog\n\n## [2.3.4]\n<!-- TODO: fill in notes later -->\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a section that is only a comment has no notes" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [Unreleased]\n~~~markdown\n~~~ ~~~\n## [2.3.4]\n- Example.\n~~~\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: '~~~ ~~~' doesn't close a fence" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [2.3.4]\n- Real.\n\n ## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: an indented heading ends the section" test "$OUTPUT" = "- Real."
print -r -- $'# Changelog\n\n  ## [2.3.4] - 2026-01-01\n- Indented.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: an indented version heading counts" test "$OUTPUT" = "- Indented."
print -r -- $'# Changelog\n\n## [2.3.4]\n- Plain.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a heading without a date counts" test "$OUTPUT" = "- Plain."
print -r -- $'# Changelog\n\n## [2.3.4]\n\n##\t[2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a tab heading ends an empty section" test -z "$OUTPUT"
run scripts/release-check.sh v2.3.4
check "check: refuses an empty section before a tab heading" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [2.3.4]\n\n##\nUnrelated.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a bare ## ends an empty section" test -z "$OUTPUT"
run scripts/release-check.sh v2.3.4
check "check: refuses an empty section before a bare ##" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [2.3.4]\n\nArchive\n=======\n- Old notes.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a Setext = heading ends an empty section" test -z "$OUTPUT"
run scripts/release-check.sh v2.3.4
check "check: refuses an empty section before a Setext heading" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [2.3.4]\n```\n\n```\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a section with only an empty fence has no notes" test -z "$OUTPUT"
run scripts/release-check.sh v2.3.4
check "check: refuses a section with only an empty fence" contains "$OUTPUT" "no notes for 2.3.4"
for html in '<div></div>' '<p>\n</p>' '<details><summary></summary></details>'; do
    print -r -- "# Changelog"$'\n\n'"## [2.3.4]"$'\n'"${(g::)html}"$'\n\n'"## [2.3.3]"$'\n'"- Old." > "$CHECKOUT/CHANGELOG.md"
    run scripts/release-check.sh v2.3.4
    check "check: refuses a section of empty HTML (${html//\\n/ })" contains "$OUTPUT" "no notes for 2.3.4"
done
print -r -- $'# Changelog\n\n## [2.3.4]\n<p>Fixed a crash.</p>\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: HTML with text in it is notes" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n[compare]: https://example.com/compare\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: refuses a section of only link reference definitions" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [2.3.4]\n```xml\n<setting enabled="false"/>\n```\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: a fenced XML example is notes" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n```sh\n# Restart the app before retrying.\n```\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: a fenced shell comment (# …) is notes" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n<https://example.com/changelog/2.3.4>\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: an autolink alone is notes (GitHub shows the link)" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n<mailto:help@example.com>\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: a mailto autolink alone is notes" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n<support@example.com>\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: an email autolink alone is notes" test $STATUS -eq 0
for title in '"Compare"' "'Compare'" '(Compare)'; do
    print -r -- $'# Changelog\n\n## [2.3.4]\n[compare]: https://example.com/compare\n  '"$title"$'\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
    run scripts/release-check.sh v2.3.4
    check "check: refuses a link definition with its title $title on the next line" contains "$OUTPUT" "no notes for 2.3.4"
    print -r -- $'# Changelog\n\n## [2.3.4]\n[compare]:\n  https://example.com/compare\n  '"$title"$'\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
    run scripts/release-check.sh v2.3.4
    check "check: refuses a two-line link definition with its title $title on the third line" contains "$OUTPUT" "no notes for 2.3.4"
done
print -r -- $'# Changelog\n\n## [2.3.4]\n- Fixed it.\n"Quoted" text after a list is notes.\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: a quoted line that follows no link definition is notes" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n"Compare"\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: a quoted line alone is notes" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n[compare]: https://example.com/compare\n  "Compare\n  the versions"\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: refuses a link definition with a title over two lines" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [2.3.4]\n[com\\]pare]: https://example.com/compare\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: refuses a link definition with an escaped bracket in its label" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [2.3.4]\n[compare]: https://example.com/compare\n"Unclosed quote starts a paragraph\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: an unclosed quote after a link definition is notes (a paragraph, not a title)" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n[compare]: https://example.com/compare\n\n"Compare"\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: a quoted line after a blank line is notes, not a title" test $STATUS -eq 0
print -r -- $'# Changelog\n\n## [2.3.4]\n[compare]:\n  https://example.com/compare\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-check.sh v2.3.4
check "check: refuses a link reference definition with its URL on the next line" contains "$OUTPUT" "no notes for 2.3.4"
print -r -- $'# Changelog\n\n## [2.3.4]\n- Fixed a crash.\n\n  ## Details\n  More text.\n- Second.\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a ## heading inside a list item ends nothing" test "$OUTPUT" = $'- Fixed a crash.\n\n  ## Details\n  More text.\n- Second.'
print -r -- $'# Changelog\n\n## [2.3.4]\n- Fixed a crash.\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: an unindented ## after a list item still ends the section" test "$OUTPUT" = "- Fixed a crash."
for rule in '---' '***' '- - -' '* * *\n___'; do
    print -r -- "# Changelog"$'\n\n'"## [2.3.4]"$'\n'"${(g::)rule}"$'\n\n'"## [2.3.3]"$'\n'"- Old." > "$CHECKOUT/CHANGELOG.md"
    run scripts/release-notes.sh 2.3.4
    check "notes: a section with only a rule ($rule) has no notes" test -z "$OUTPUT"
    run scripts/release-check.sh v2.3.4
    check "check: refuses a section with only a rule ($rule)" contains "$OUTPUT" "no notes for 2.3.4"
done
print -r -- $'# Changelog\n\n## [2.3.4]\n~~~\nmake\n~~~\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a fence with code in it is notes" test "$OUTPUT" = $'~~~\nmake\n~~~'
print -r -- $'# Changelog\n\n## [2.3.4]\n- Real.\n\nOlder\n-----\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a Setext - heading ends the section" test "$OUTPUT" = "- Real."
print -r -- $'# Changelog\n\n## [2.3.4]\n- Real.\n---\n- More.\n\n---\n- Last.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: --- under a list item or a blank line is a rule" test "$OUTPUT" = $'- Real.\n---\n- More.\n\n---\n- Last.'
print -r -- $'# Changelog\n\n## [2.3.4]\n\nOlder\nreleases\n=======\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a two-line Setext heading ends an empty section" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [2.3.4]\n- Run:\n\n    make\n---\n- More.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: --- after an indented code block is a rule" test "$OUTPUT" = $'- Run:\n\n    make\n---\n- More.'
print -r -- $'# Changelog\n\n## [2.3.4] ##  \n- Closed.\n\n## [2.3.3]   \n- Older.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: closing #s and trailing spaces on the heading" test "$OUTPUT" = "- Closed."
run scripts/release-notes.sh 2.3.3
check "notes: trailing spaces on an undated heading" test "$OUTPUT" = "- Older."
print -r -- $'# Changelog\n\n## [Unreleased]\n```make``` runs it.\n\n## [2.3.4]\n- Real.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check 'notes: ```code``` opening a paragraph is no fence' test "$OUTPUT" = "- Real."
print -r -- $'# Changelog\n\n## [2.3.4]\n### Fixed\n---\n- Real.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: --- under an ATX subheading is a rule" test "$OUTPUT" = $'### Fixed\n---\n- Real.'
print -r -- $'# Changelog\n\n## [2.3.4]\n\n```x``` Archive\n=======\n- Old notes.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a Setext heading opening with a code span ends an empty section" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [2.3.4]\n- A long entry\n  wrapped here.\n---\n- Later.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: --- under a wrapped list item is a rule" test "$OUTPUT" = $'- A long entry\n  wrapped here.\n---\n- Later.'
print -r -- $'# Changelog\n\n## [2.3.4]\n> Important change.\n---\n- Fixed.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: --- under a block quote is a rule" test "$OUTPUT" = $'> Important change.\n---\n- Fixed.'
print -r -- $'# Changelog\r\n\r\n## [2.3.4]\r\n```\r\n## [9.9]\r\n```\r\n- New.\r\n\r\n## [2.3.3]\r\n- Old.\r' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a CRLF changelog closes its fence and stops at the next version" test "$OUTPUT" = $'```\n## [9.9]\n```\n- New.'
print -r -- $'# Changelog\n\n## [2.3.4]\nFixed a crash.\n***\nOlder releases\n==============\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: *** is a rule, the Setext heading after it ends the section" test "$OUTPUT" = $'Fixed a crash.\n***'
print -r -- $'# Changelog\n\n## [Unreleased]\n<pre>\n## [2.3.4]\nexample\n</pre>\n' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: ## [x] inside <pre> is no section" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [Unreleased]\n<div>\n## [2.3.4]\nexample\n</div>\n' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: ## [x] inside a <div> block is no section" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n## [2.3.4]\n<details>\n<summary>More</summary>\n\n- Inside.\n</details>\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: an HTML block in the section is kept, the next version still ends it" test "$OUTPUT" = $'<details>\n<summary>More</summary>\n\n- Inside.\n</details>'
print -r -- $'# Changelog\n\n## [2.3.4]\n### Fixed\n\n## [2.3.3]\n- Old.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a section with only a subheading has no notes" test -z "$OUTPUT"
print -r -- $'# Changelog\n\n##\t[2.3.4]\n- Tabbed.\n\n#\tOther\n- Not notes.' > "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 2.3.4
check "notes: a tab version heading counts, a tab # heading ends it" test "$OUTPUT" = "- Tabbed."
cp "$ROOT/changelog.bak" "$CHECKOUT/CHANGELOG.md"
run scripts/release-notes.sh 9.9.9
check "notes: unknown version is empty" test -z "$OUTPUT"

run scripts/release-check.sh v2.3.4
check "check: matching tag passes" test $STATUS -eq 0
run scripts/release-check.sh v2.3.5
check "check: other tag fails" test $STATUS -ne 0
check "check: says what it expected" contains "$OUTPUT" "expected v2.3.4"
run scripts/release-check.sh 2.3.4
check "check: tag without v fails" test $STATUS -ne 0
for bad in "2. 3.4" $'2.3.\n4' "2.3.4 " "02.3.4"; do
    print -rn -- "$bad" > "$CHECKOUT/VERSION"
    run scripts/release-check.sh v2.3.4
    check "check: refuses VERSION '${bad//$'\n'/\\n}' as build.sh does" contains "$OUTPUT" "VERSION must be MAJOR.MINOR.PATCH"
    run scripts/publish-release.sh --dry-run
    check "publish: refuses VERSION '${bad//$'\n'/\\n}'" contains "$OUTPUT" "VERSION must be MAJOR.MINOR.PATCH"
done
print 2.3.5 > "$CHECKOUT/VERSION"
run scripts/release-check.sh v2.3.5
check "check: missing notes fail" test $STATUS -ne 0
check "check: names the problem" contains "$OUTPUT" "no notes for 2.3.5"

new_checkout b
# The tag the release is published for: three commits, so the build number is 3.
G=(git -C "$CHECKOUT" -c user.name=t -c user.email=t@t)
$G init -q && $G add -A && $G commit -qm 1 && $G commit -q --allow-empty -m 2 && $G commit -q --allow-empty -m 3 && $G tag v2.3.4
# GitHub's S4kr0s/EasyUnquarantine (a local bare repo standing in for it) holds the same tag, as after the tag push.
# origin is a fork that always holds a matching tag: publish-release must look at GitHub's, not origin's.
git init -q --bare "$ROOT/github.git" && $G push -q "$ROOT/github.git" v2.3.4
git init -q --bare "$ROOT/fork.git" && $G remote add origin "$ROOT/fork.git" && $G push -q origin v2.3.4
# A mirror git rewrites github.com's URL to, with a matching tag: only GitHub's API may count.
$G config url."$ROOT/fork.git".insteadOf https://github.com/S4kr0s/EasyUnquarantine.git
run scripts/publish-release.sh --dryrun
check "publish: an unknown option is refused, not a live publish" test $STATUS -eq 2
check "publish: names the option" contains "$OUTPUT" "unknown option '--dryrun'"
run env -u GITHUB_ACTIONS -u GITHUB_WORKFLOW_REF scripts/publish-release.sh
check "publish: a live publish outside Actions is refused" test $STATUS -eq 1
check "publish: says to publish through the workflow" contains "$OUTPUT" "only from the release workflow"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/ci.yml@refs/heads/main scripts/publish-release.sh
check "publish: a live publish from another workflow is refused" contains "$OUTPUT" "only from the release workflow"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 scripts/publish-release.sh
check "publish: release.yml gets past the workflow check" contains "$OUTPUT" "EasyUnquarantine-2.3.4.zip is missing"
run scripts/publish-release.sh --dry-run
check "publish: refuses without build output" test $STATUS -ne 0
check "publish: names the missing file" contains "$OUTPUT" "EasyUnquarantine-2.3.4.zip is missing"
mkdir -p "$CHECKOUT/build/release"
REL=$CHECKOUT/build/release
: > "$REL/EasyUnquarantine-2.3.4.zip"
run scripts/publish-release.sh --dry-run
check "publish: refuses without appcast" contains "$OUTPUT" "appcast.xml is missing"
: > "$REL/appcast.xml"
run scripts/publish-release.sh --dry-run
check "publish: refuses an empty appcast" test $STATUS -ne 0

# A real zip of an app carrying a throwaway SUPublicEDKey, and real Ed25519 signatures over it.
# Ed25519 through CryptoKit, compiled once (CI's OpenSSL 1.1.1 can't sign Ed25519).
ED25519=$ROOT/ed25519
swiftc -O "$REPO/Tests/Support/ed25519.swift" -o "$ED25519" || { print -u2 "cannot build the Ed25519 helper"; exit 1; }
KEY_PRIV=$("$ED25519" new) OTHER_PRIV=$("$ED25519" new)
KEY=$("$ED25519" public "$KEY_PRIV")
mkdir -p "$ROOT/app/EasyUnquarantine.app/Contents"
plutil -create xml1 "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
plutil -insert SUPublicEDKey -string "$KEY" "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
plutil -insert CFBundleVersion -string 3 "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
plutil -insert EasyUnquarantineSourceCommit -string "$($G rev-parse HEAD)" "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
plutil -insert SUFeedURL -string https://github.com/S4kr0s/EasyUnquarantine/releases/latest/download/appcast.xml "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string 2.3.4 "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
plutil -insert LSMinimumSystemVersion -string 15.0 "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
rm "$REL/EasyUnquarantine-2.3.4.zip"
ditto -c -k --keepParent "$ROOT/app/EasyUnquarantine.app" "$REL/EasyUnquarantine-2.3.4.zip"
SIZE=$(stat -f %z "$REL/EasyUnquarantine-2.3.4.zip")
SIG=$("$ED25519" sign "$KEY_PRIV" "$REL/EasyUnquarantine-2.3.4.zip")
OTHER_SIG=$("$ED25519" sign "$OTHER_PRIV" "$REL/EasyUnquarantine-2.3.4.zip")
NS=http://www.andymatuschak.org/xml-namespaces/sparkle
URL=https://github.com/S4kr0s/EasyUnquarantine/releases/download/v2.3.4/EasyUnquarantine-2.3.4.zip
feed() { print -r -- "<rss xmlns:sparkle=\"${NSX:-$NS}\"><channel>$1</channel></rss>" > "$REL/appcast.xml" }
item() { print -r -- "<item><sparkle:version>${BUILDNO:-3}</sparkle:version><sparkle:shortVersionString>2.3.4</sparkle:shortVersionString>${EXTRA-<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion><sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>}<enclosure url=\"${2:-$URL}\" length=\"${3:-$SIZE}\" $1/></item>" }

: > "$REL/EasyUnquarantine-2.3.4.zip.empty"
mv "$REL/EasyUnquarantine-2.3.4.zip" "$REL/real.zip"; mv "$REL/EasyUnquarantine-2.3.4.zip.empty" "$REL/EasyUnquarantine-2.3.4.zip"
feed "$(item "sparkle:edSignature=\"$SIG\"")"
run scripts/publish-release.sh --dry-run
check "publish: refuses a zip without the app's public key" contains "$OUTPUT" "no EasyUnquarantine.app with SUPublicEDKey"
mv "$REL/real.zip" "$REL/EasyUnquarantine-2.3.4.zip"
print -r -- "<rss><channel><item><enclosure url=\"$URL\"" > "$REL/appcast.xml"
run scripts/publish-release.sh --dry-run
check "publish: refuses a partial appcast" contains "$OUTPUT" "not well-formed"
feed "$(item '')"
run scripts/publish-release.sh --dry-run
check "publish: refuses an unsigned appcast" contains "$OUTPUT" "no EdDSA signature"
feed "<!-- sparkle:edSignature=\"$SIG\" -->$(item '')"
run scripts/publish-release.sh --dry-run
check "publish: a signature in a comment doesn't count" contains "$OUTPUT" "no EdDSA signature"
feed "$(item 'sparkle:edSignature=" "')"
run scripts/publish-release.sh --dry-run
check "publish: refuses an empty signature" contains "$OUTPUT" "no EdDSA signature"
NSX=s feed "$(item "sparkle:edSignature=\"$SIG\"")"
run scripts/publish-release.sh --dry-run
check "publish: a signature outside Sparkle's namespace doesn't count" contains "$OUTPUT" "sparkle:edSignature on the enclosure"
feed "$(item "sparkle:edSignature=\"$SIG\"" https://github.com/S4kr0s/EasyUnquarantine/releases/download/v2.3.3/EasyUnquarantine-2.3.3.zip)"
run scripts/publish-release.sh --dry-run
check "publish: refuses an appcast for another version" contains "$OUTPUT" "exactly one enclosure for EasyUnquarantine-2.3.4.zip"
feed "$(item "sparkle:edSignature=\"$SIG\"" "$URL" 12)"
run scripts/publish-release.sh --dry-run
check "publish: refuses a wrong length" contains "$OUTPUT" "not the zip's size"
feed "$(item "sparkle:edSignature=\"$OTHER_SIG\"")"
run scripts/publish-release.sh --dry-run
check "publish: refuses a signature from another key" contains "$OUTPUT" "does not verify against SUPublicEDKey"
print -r -- "<rss xmlns:sparkle=\"$NS\"><ignored>$(item "sparkle:edSignature=\"$SIG\"")</ignored></rss>" > "$REL/appcast.xml"
run scripts/publish-release.sh --dry-run
check "publish: an item outside rss/channel doesn't count" contains "$OUTPUT" "exactly one enclosure"
BUILDNO=1; feed "$(item "sparkle:edSignature=\"$SIG\"")"; unset BUILDNO
run scripts/publish-release.sh --dry-run
check "publish: refuses a build number other than the app's" contains "$OUTPUT" "build 3 as sparkle:version"
EXTRA="<sparkle:minimumSystemVersion>999.0</sparkle:minimumSystemVersion>"; feed "$(item "sparkle:edSignature=\"$SIG\"")"; unset EXTRA
run scripts/publish-release.sh --dry-run
check "publish: refuses an appcast that hides the update from every supported Mac" contains "$OUTPUT" "requires macOS 999.0"
EXTRA="<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion><sparkle:minimumSystemVersion>999.0</sparkle:minimumSystemVersion>"; feed "$(item "sparkle:edSignature=\"$SIG\"")"; unset EXTRA
run scripts/publish-release.sh --dry-run
check "publish: refuses a second minimumSystemVersion" contains "$OUTPUT" "gives sparkle:minimumSystemVersion more than once"
feed "$(item "sparkle:edSignature=\"$SIG\" sparkle:version=\"1\"")"
run scripts/publish-release.sh --dry-run
check "publish: refuses a version on the enclosure" contains "$OUTPUT" "other than url, length, type and sparkle:edSignature on the enclosure"
feed "$(item "sparkle:edSignature=\"$SIG\"" | sed 's|</item>|<enclosure xmlns="urn:other" xml:lang="de" url="https://example.com/x.zip" length="1"/></item>|')"
run scripts/publish-release.sh --dry-run
check "publish: refuses a second enclosure in another default namespace" contains "$OUTPUT" "exactly one item with one enclosure"
# Sparkle reads "sparkle:version" literally, even with the prefix bound elsewhere and the signature under another prefix.
feed "$(item "xmlns:sparkle=\"urn:other\" xmlns:sp=\"$NS\" sp:edSignature=\"$SIG\" sparkle:version=\"1\"")"
run scripts/publish-release.sh --dry-run
check "publish: refuses a rebound sparkle:version on the enclosure" contains "$OUTPUT" "on the enclosure"
feed "$(print -r -- "$(item "sparkle:edSignature=\"$SIG\"")" | sed "s|<sparkle:version>3</sparkle:version>|<sp:version xmlns:sp=\"$NS\">3</sp:version><sparkle:version xmlns:sparkle=\"urn:other\">1</sparkle:version>|")"
run scripts/publish-release.sh --dry-run
check "publish: refuses a rebound sparkle:version element" test $STATUS -ne 0
EXTRA="<sparkle:maximumSystemVersion>15.0</sparkle:maximumSystemVersion>"; feed "$(item "sparkle:edSignature=\"$SIG\"")"; unset EXTRA
run scripts/publish-release.sh --dry-run
check "publish: refuses another Sparkle condition" contains "$OUTPUT" "a Sparkle condition other than"
feed "$(item "sparkle:edSignature=\"$SIG\"" | sed 's|</item>|<x:extra/></item>|')"
run scripts/publish-release.sh --dry-run
check "publish: refuses an undeclared prefix" contains "$OUTPUT" "namespace errors"
feed "$(item "sparkle:edSignature=\"$SIG\"" | sed 's|</item>|\&m;</item>|')"
sed -i '' "1s|^|<!DOCTYPE rss [<!ENTITY m \"<sparkle:maximumSystemVersion xmlns:sparkle='$NS'>14.0</sparkle:maximumSystemVersion>\">]>|" "$REL/appcast.xml"
run scripts/publish-release.sh --dry-run
check "publish: refuses an entity that adds elements" contains "$OUTPUT" "DOCTYPE or entity"
iconv -f UTF-8 -t UTF-16 "$REL/appcast.xml" > "$ROOT/utf16.xml" && mv "$ROOT/utf16.xml" "$REL/appcast.xml"
run scripts/publish-release.sh --dry-run
check "publish: refuses a UTF-16 appcast" contains "$OUTPUT" "must be UTF-8"
feed "$(item "sparkle:edSignature=\"$SIG\"" | sed 's|</item>|<?description x?></item>|')"
run scripts/publish-release.sh --dry-run
check "publish: refuses a processing instruction" contains "$OUTPUT" "processing instructions"
for notes in '<description><![CDATA[<img src="https://example.com/p.png">]]></description>' '<sparkle:releaseNotesLink>https://example.com/n.html</sparkle:releaseNotesLink>' '<sparkle:fullReleaseNotesLink xmlns:sparkle="urn:other">https://example.com/n.html</sparkle:fullReleaseNotesLink>'; do
    EXTRA="<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion><sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>$notes"; feed "$(item "sparkle:edSignature=\"$SIG\"")"; unset EXTRA
    run scripts/publish-release.sh --dry-run
    check "publish: refuses release notes ${notes[2,30]}" contains "$OUTPUT" "has release notes"
done
EXTRA="<sparkle:hardwareRequirements>x86_64</sparkle:hardwareRequirements>"; feed "$(item "sparkle:edSignature=\"$SIG\"")"; unset EXTRA
run scripts/publish-release.sh --dry-run
check "publish: refuses hardware requirements other than arm64" contains "$OUTPUT" "a Sparkle condition other than"
EXTRA=""; feed "$(item "sparkle:edSignature=\"$SIG\"")"; unset EXTRA
run scripts/publish-release.sh --dry-run
check "publish: an item without minimumSystemVersion is fine" test $STATUS -eq 0
feed "$(item "sparkle:edSignature=\"$SIG\"")"
STAPLE_RC=65 run scripts/publish-release.sh --dry-run
check "publish: refuses a zip without a stapled ticket" contains "$OUTPUT" "no stapled notarization ticket"
SPCTL_SOURCE="Unnotarized Developer ID" run scripts/publish-release.sh --dry-run
check "publish: refuses an unnotarized build" contains "$OUTPUT" "not accept"
check "publish: nothing published when unnotarized" test -z "${(M)OUTPUT:#*gh release create*}"
rm -f "$GH_LOG"
SPCTL_SOURCE="Unnotarized Developer ID" run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 scripts/publish-release.sh
check "publish (live): refuses an unnotarized build" test $STATUS -ne 0
check "publish (live): gh never creates a release for it" test -z "$(grep 'release create' "$GH_LOG" 2>/dev/null)"
# Another feed, another commit: rebuild the zip with a changed Info.plist and sign it again.
rezip() {
    rm "$REL/EasyUnquarantine-2.3.4.zip"
    ditto -c -k --keepParent "$ROOT/app/EasyUnquarantine.app" "$REL/EasyUnquarantine-2.3.4.zip"
    SIZE=$(stat -f %z "$REL/EasyUnquarantine-2.3.4.zip")
    SIG=$("$ED25519" sign "$KEY_PRIV" "$REL/EasyUnquarantine-2.3.4.zip")
    feed "$(item "sparkle:edSignature=\"$SIG\"")"
}
plutil -replace SUFeedURL -string https://updates.example.com/appcast.xml "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"; rezip
run scripts/publish-release.sh --dry-run
check "publish: refuses a build that checks another feed" contains "$OUTPUT" "checks another feed"
plutil -replace SUFeedURL -string https://github.com/S4kr0s/EasyUnquarantine/releases/latest/download/appcast.xml "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
plutil -replace CFBundleVersion -string 4 "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"; BUILDNO=4; rezip; unset BUILDNO
run scripts/publish-release.sh --dry-run
check "publish: refuses a build from another commit" contains "$OUTPUT" "built from another commit"
plutil -replace CFBundleVersion -string 3 "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"
# A sibling commit with the same count and VERSION: only the stamped commit tells them apart.
plutil -replace EasyUnquarantineSourceCommit -string 0123456789abcdef0123456789abcdef01234567 "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"; rezip
run scripts/publish-release.sh --dry-run
check "publish: refuses a build from a sibling commit with the same count" contains "$OUTPUT" "was not built from v2.3.4's commit"
plutil -replace EasyUnquarantineSourceCommit -string "$($G rev-parse HEAD)" "$ROOT/app/EasyUnquarantine.app/Contents/Info.plist"; rezip
feed "$(item "sparkle:edSignature=\"$SIG\"")<item><sparkle:version>9</sparkle:version><enclosure url=\"https://example.com/EasyUnquarantine-9.zip\" length=\"1\"/></item>"
run scripts/publish-release.sh --dry-run
check "publish: refuses a second, unverified item" contains "$OUTPUT" "exactly one item"
feed "$(item "sparkle:edSignature=\"$SIG\"")"
git -C "$ROOT/github.git" update-ref refs/tags/v2.3.4 "$($G rev-parse HEAD~1)"
run scripts/publish-release.sh --dry-run
check "publish: refuses when GitHub's tag is another commit, even if origin's and a URL-rewrite mirror's match" contains "$OUTPUT" "S4kr0s/EasyUnquarantine's v2.3.4 is"
git -C "$ROOT/github.git" update-ref -d refs/tags/v2.3.4
run scripts/publish-release.sh --dry-run
check "publish: refuses when GitHub has no such tag" contains "$OUTPUT" "is 'missing'"
$G tag -f -a -m annotated v2.3.4 >/dev/null; $G push -q -f "$ROOT/github.git" v2.3.4
run scripts/publish-release.sh --dry-run
check "publish: an annotated tag on GitHub matches" test $STATUS -eq 0
$G commit -q --allow-empty -m after-tag
run scripts/publish-release.sh --dry-run
check "publish: refuses when HEAD is not the tag" contains "$OUTPUT" "HEAD is not v2.3.4"
$G reset -q --hard v2.3.4
print -- "- Uncommitted draft." >> "$CHECKOUT/CHANGELOG.md"
run scripts/publish-release.sh --dry-run
check "publish: refuses notes that differ from the tag's" contains "$OUTPUT" "CHANGELOG.md differs from v2.3.4's"
$G checkout -q CHANGELOG.md
# An older release on a branch with more commits: build 3 would go backward from its build 5.
# Only GitHub's tags count, so the older release is pushed there and not tagged here.
SIDE=$($G commit-tree -p HEAD -m side1 'HEAD^{tree}'); SIDE=$($G commit-tree -p $SIDE -m side2 'HEAD^{tree}')
git -C "$ROOT/github.git" fetch -q "$CHECKOUT" "$SIDE" && git -C "$ROOT/github.git" update-ref refs/tags/v2.3.3 $SIDE
run scripts/publish-release.sh --dry-run
check "publish: a tag that was never released doesn't count" test $STATUS -eq 0
print v2.3.3 > "$GH_RELEASES"
run scripts/publish-release.sh --dry-run
check "publish: refuses a build number below an earlier release's on GitHub" contains "$OUTPUT" "build 3 is not above v2.3.3's build 5"
GH_API_RC=1 run scripts/publish-release.sh --dry-run
check "publish: refuses when GitHub's releases can't be listed" contains "$OUTPUT" "cannot list S4kr0s/EasyUnquarantine's releases"
: > "$GH_RELEASES"
git -C "$ROOT/github.git" update-ref -d refs/tags/v2.3.3
# A release on GitHub whose commit this clone doesn't have (tags not fetched) can't be compared.
ELSEWHERE=$(git -C "$ROOT/github.git" commit-tree 4b825dc642cb6eb9a060e54bf8d69288fbee4904 -m elsewhere)
git -C "$ROOT/github.git" update-ref refs/tags/v2.3.1 $ELSEWHERE
print v2.3.1 > "$GH_RELEASES"
run scripts/publish-release.sh --dry-run
check "publish: refuses when an earlier release's commit is not here" contains "$OUTPUT" "is not in this clone"
git -C "$ROOT/github.git" update-ref -d refs/tags/v2.3.1
: > "$GH_RELEASES"
$G rev-parse HEAD > "$CHECKOUT/.git/shallow"
run scripts/publish-release.sh --dry-run
check "publish: refuses a shallow clone" contains "$OUTPUT" "shallow clone"
rm "$CHECKOUT/.git/shallow"
$G tag v2.3.2 HEAD~1; $G push -q "$ROOT/github.git" v2.3.2
print v2.3.2 > "$GH_RELEASES"
# A v* tag that is no release, on the same commit or a later one, doesn't count.
git -C "$ROOT/github.git" fetch -q "$CHECKOUT" "$SIDE"
git -C "$ROOT/github.git" update-ref refs/tags/vendor-snapshot "$($G rev-parse HEAD)"
git -C "$ROOT/github.git" update-ref refs/tags/v2.4.0-beta $SIDE
run scripts/publish-release.sh --dry-run
check "publish: dry run succeeds" test $STATUS -eq 0
check "publish: v* tags that are no release don't block it" test -z "${(M)OUTPUT:#*is not above*}"
check "publish: goes to github.com/S4kr0s/EasyUnquarantine whatever GH_REPO says" contains "$OUTPUT" "--repo github.com/S4kr0s/EasyUnquarantine"
check "publish: tag, both assets, verified tag" contains "$OUTPUT" "gh release create v2.3.4 build/release/EasyUnquarantine-2.3.4.zip build/release/appcast.xml"
check "publish: --verify-tag" contains "$OUTPUT" "--verify-tag"
check "publish: notes from CHANGELOG" contains "$OUTPUT" "- The thing."
# A live publish from release.yml runs gh (the stand-in), even with GH_HOST and GH_REPO pointing elsewhere.
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_HOST=ghe.example.com GH_REPO=someone/fork scripts/publish-release.sh
check "publish (live): exit 0" test $STATUS -eq 0
check "publish (live): gh got the tag, both assets, --verify-tag and the repo" contains "$(<$GH_LOG)" "gh release create v2.3.4 build/release/EasyUnquarantine-2.3.4.zip build/release/appcast.xml --title EasyUnquarantine 2.3.4 (publishing, run "
check "publish (live): --verify-tag --repo github.com/S4kr0s/EasyUnquarantine" contains "$(<$GH_LOG)" "--verify-tag --repo github.com/S4kr0s/EasyUnquarantine"
# The feed is releases/latest: this release has the highest build, so it must be latest whatever its
# version or date (GitHub would otherwise keep a higher version such as v2.0.0 as latest).
check "publish (live): uploads a draft first" contains "$(<$GH_LOG)" "--repo github.com/S4kr0s/EasyUnquarantine --draft"
check "publish (live): then publishes that draft, by its id, as latest" contains "$(<$GH_LOG)" "gh api --hostname github.com -X PATCH repos/S4kr0s/EasyUnquarantine/releases/42 -F draft=false -f name=EasyUnquarantine 2.3.4 -f make_latest=true"
check "publish (live): releases listed from github.com's S4kr0s/EasyUnquarantine" contains "$(<$GH_LOG)" "gh api --hostname github.com --paginate repos/S4kr0s/EasyUnquarantine/releases"
check "publish (live): GH_HOST doesn't reach gh" test -z "$(grep -l 'GH_HOST=' "$GH_LOG")"
check "publish (live): GH_REPO doesn't reach gh" test -z "$(grep -l 'GH_REPO=' "$GH_LOG")"
check "publish (live): no draft deleted" test -z "$(grep -e 'release delete' -e '-X DELETE' "$GH_LOG")"
check "publish (live): notes passed" contains "$(<$GH_LOG)" "- The thing."
# The tag moves on GitHub while the release is prepared: nothing is published.
rm -f "$GH_LOG"; : > "$GH_RELEASES"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_IS_DRAFT=true GH_TAG_MOVES_TO=0123456789abcdef0123456789abcdef01234567 scripts/publish-release.sh
check "publish (tag moved): exit 1" test $STATUS -ne 0
check "publish (tag moved): says so" contains "$OUTPUT" "moved while publishing"
check "publish (tag moved): only a draft was created" contains "$(<$GH_LOG)" "--repo github.com/S4kr0s/EasyUnquarantine --draft"
check "publish (tag moved): the draft is never published" test -z "$(grep -e 'release edit' -e '-X PATCH' "$GH_LOG")"
check "publish (tag moved): the draft is deleted" contains "$(<$GH_LOG)" "gh api --hostname github.com -X DELETE repos/S4kr0s/EasyUnquarantine/releases/42"
# The first release: no release published yet.
rm -f "$GH_LOG"; : > "$GH_RELEASES"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 scripts/publish-release.sh
check "publish (first release): exit 0" test $STATUS -eq 0
check "publish (first release): gh got the tag and both assets" contains "$(<$GH_LOG)" "gh release create v2.3.4 build/release/EasyUnquarantine-2.3.4.zip build/release/appcast.xml"
print v2.3.2 > "$GH_RELEASES"
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_RC=1 GH_IS_DRAFT=false scripts/publish-release.sh
check "publish (live): a failed gh fails the publish" test $STATUS -ne 0
check "publish (live): that failure came from gh release create" contains "$(<$GH_LOG)" "gh release create v2.3.4"
check "publish (live): a published release is never deleted" test -z "$(grep -e 'release delete' -e '-X DELETE' "$GH_LOG")"
# An upload that fails after the draft exists: the draft goes, so a rerun starts clean.
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_RC=1 GH_IS_DRAFT=true scripts/publish-release.sh
check "publish (failed upload): exit 1" test $STATUS -ne 0
check "publish (failed upload): the draft is deleted afterwards" contains "$(tail -1 "$GH_LOG")" "gh api --hostname github.com -X DELETE repos/S4kr0s/EasyUnquarantine/releases/42"
# The create fails and the draft found under the tag is someone else's (saved meanwhile): it stays.
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_RC=1 GH_DRAFT_NAME="Maintainer notes" scripts/publish-release.sh
check "publish (failed create, other draft): exit 1" test $STATUS -ne 0
check "publish (failed create, other draft): that draft is not deleted" test -z "$(grep -e 'release delete' -e '-X DELETE' "$GH_LOG")"
# GitHub rejects the final publish: the draft goes, so rerunning the workflow starts clean.
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_EDIT_RC=1 scripts/publish-release.sh
check "publish (failed publish): exit 1" test $STATUS -ne 0
check "publish (failed publish): the draft is deleted afterwards" contains "$(tail -1 "$GH_LOG")" "gh api --hostname github.com -X DELETE repos/S4kr0s/EasyUnquarantine/releases/42"
# The publish request errors but GitHub did publish (the response was lost): the live release stays.
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_EDIT_RC=1 GH_PUBLISHED_ANYWAY=1 scripts/publish-release.sh
check "publish (published despite an error): exit 1" test $STATUS -ne 0
check "publish (published despite an error): the release is not deleted" test -z "$(grep -e 'release delete' -e '-X DELETE' "$GH_LOG")"
check "publish (published despite an error): says so" contains "$OUTPUT" "is published"
# The workflow is cancelled right after the draft is uploaded: the draft goes, so a rerun starts clean.
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_CANCEL_AFTER_CREATE=1 scripts/publish-release.sh
check "publish (cancelled): exit non-zero" test $STATUS -ne 0
check "publish (cancelled): nothing published" test -z "$(grep -e 'release edit' -e '-X PATCH' "$GH_LOG")"
check "publish (cancelled): the draft is deleted" contains "$(<$GH_LOG)" "gh api --hostname github.com -X DELETE repos/S4kr0s/EasyUnquarantine/releases/42"
# Someone replaces the draft under the tag after it was uploaded: theirs is neither published nor deleted.
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_DRAFT_NAME="Maintainer notes" scripts/publish-release.sh
check "publish (draft replaced): exit 1" test $STATUS -ne 0
check "publish (draft replaced): says so" contains "$OUTPUT" "cannot find the draft this run created"
check "publish (draft replaced): nothing published" test -z "$(grep -e 'release edit' -e '-X PATCH' "$GH_LOG")"
check "publish (draft replaced): nothing deleted" test -z "$(grep -e 'release delete' -e '-X DELETE' "$GH_LOG")"
# A draft someone saved for the tag before the run: refused, and neither replaced nor deleted.
rm -f "$GH_LOG"
run env GITHUB_ACTIONS=true GITHUB_WORKFLOW_REF=S4kr0s/EasyUnquarantine/.github/workflows/release.yml@refs/tags/v2.3.4 GH_DRAFT_BEFORE=true scripts/publish-release.sh
check "publish (existing draft): exit 1" test $STATUS -ne 0
check "publish (existing draft): says so" contains "$OUTPUT" "already has a draft for v2.3.4"
check "publish (existing draft): nothing created" test -z "$(grep 'release create' "$GH_LOG")"
check "publish (existing draft): nothing deleted" test -z "$(grep -e 'release delete' -e '-X DELETE' "$GH_LOG")"

# The workflows: release.yml runs only for v* tags, in the release environment, with the full history.
WF=$REPO/.github/workflows/release.yml
ON=$(awk '/^on:/{f=1;next} f&&/^[^ ]/{f=0} f' "$WF")
OUTPUT=$ON
check "release.yml: push trigger only" test "$(print -r -- "$ON" | sed 's/[[:space:]]*#.*//' | grep -v '^[[:space:]]*$' | tr -d ' ')" = $'push:\ntags:["v*"]'
check "release.yml: environment release" grep -q '^    environment: release$' "$WF"
check "release.yml: full history" grep -q 'fetch-depth: 0' "$WF"
check "release.yml: builds with required notarization" grep -q 'build.sh --release --require-notarization' "$WF"
check "release.yml: publishes" grep -q 'scripts/publish-release.sh' "$WF"
# No condition may skip a step or job; only the cleanup step runs always.
check "release.yml: the only condition is the cleanup's always()" test "$(grep -E '^[[:space:]]*(- )?if:' "$WF" | tr -d ' ')" = "if:always()"
job() { awk -v j="  $1:" '$0 == j {f=1; next} f && /^  [a-z_-]*:$/ {f=0} f' "$WF" }
# A failed certificate import stops its step before its own rm: the always() cleanup removes the file.
check "release.yml: cleanup removes the certificate file" contains "$(awk '/- name: Remove the keychain and key/{f=1} f' "$WF")" 'rm -f "$RUNNER_TEMP/cert.p12"'
check "release.yml: preflight checks the tag" contains "$(job preflight)" 'scripts/release-check.sh "$GITHUB_REF_NAME"'
# The "Tag is not released yet" step, run with a gh stand-in: only a confirmed 404 lets the tag through.
awk '/- name: Tag is not released yet/{f=1} f&&/run: \|/{r=1;next} r&&/^      - |^  [a-z]/{exit} r' "$WF" | sed 's/^          //' > "$ROOT/released.sh"
mkdir -p "$ROOT/ghapi"
print -r -- $'#!/bin/zsh\nprint -u2 -r -- "$GH_API_ERR"\nexit $GH_API_RC' > "$ROOT/ghapi/gh"; chmod +x "$ROOT/ghapi/gh"
released() { OUTPUT=$(PATH="$ROOT/ghapi:$PATH" GITHUB_REPOSITORY=S4kr0s/EasyUnquarantine GITHUB_REF_NAME=v1.0.0 GH_API_RC=$1 GH_API_ERR=$2 bash -e "$ROOT/released.sh" 2>&1); STATUS=$? }
released 0 ""
check "release.yml: preflight refuses an already released tag" test $STATUS -ne 0
released 1 "gh: Not Found (HTTP 404)"
check "release.yml: preflight passes a tag with no release (404)" test $STATUS -eq 0
released 1 "gh: Server Error (HTTP 502)"
check "release.yml: preflight fails on any other API error" test $STATUS -ne 0
check "release.yml: that failure says so" contains "$OUTPUT" "Couldn't check whether v1.0.0 is released"
check "release.yml: preflight checks the dependencies resolve without a token" contains "$(job preflight)" "scripts/check-dependencies.sh"
check "release.yml: preflight has no secrets and no environment" test -z "$(job preflight | grep -e 'secrets\.' -e 'environment:')"
step() { job release | awk -v s="      - name: $1" '$0 == s {f=1; next} f && /^      - / {f=0} f' }
check "release.yml: the publish step has the token" contains "$(step 'Publish the GitHub Release')" 'GH_TOKEN: ${{ github.token }}'
check "release.yml: the build step has the signing keys" contains "$(step 'Build, sign, notarize')" 'SPARKLE_PRIVATE_KEY: ${{ secrets.SPARKLE_PRIVATE_KEY }}'
check "release.yml: release waits for preflight" test -n "$(job release | grep -x '    needs: preflight')"
check "release.yml: one release run at a time" test "$(job release | awk '/^    concurrency:/{f=1;next} f&&/^    [^ ]/{f=0} f' | sed 's/[[:space:]]*#.*//' | tr -d ' ')" = $'group:release\ncancel-in-progress:false'
check "release.yml: the build step gets the notary key as content" contains "$(step 'Build, sign, notarize')" 'NOTARY_KEY_P8: ${{ secrets.APPLE_API_KEY_P8 }}'
check "release.yml: the workflow writes no notary key file (build.sh writes it only for notarytool)" test -z "$(grep -e AuthKey -e 'NOTARY_KEY:' "$WF")"
for binding in 'DEVELOPER_ID: ${{ secrets.APPLE_SIGNING_IDENTITY }}' \
    'NOTARY_KEY_ID: ${{ secrets.APPLE_API_KEY }}' 'NOTARY_ISSUER: ${{ secrets.APPLE_API_ISSUER }}' \
    'SPARKLE_PUBLIC_KEY: ${{ vars.SPARKLE_PUBLIC_KEY }}' 'SPARKLE_PRIVATE_KEY: ${{ secrets.SPARKLE_PRIVATE_KEY }}' \
    'GH_TOKEN: ${{ github.token }}'; do
    check "release.yml: passes ${binding%%:*}" grep -qF -- "$binding" "$WF"
done
check "release.yml: two jobs, preflight and release (secrets only in the release environment)" test "$(awk '/^jobs:/{f=1;next} f&&/^[^ ]/{f=0} f&&/^  [a-z_-]*:$/' "$WF" | tr -d ' :' | tr '\n' ' ')" = "preflight release "
check "ci.yml: no secrets" test -z "$(grep 'secrets\.' "$REPO/.github/workflows/ci.yml")"
if command -v actionlint >/dev/null; then
    check "actionlint" actionlint "$REPO/.github/workflows/release.yml" "$REPO/.github/workflows/ci.yml"
fi


# EasyKit 1.0.0 is the floor (Package.swift) and what Package.resolved pins.
check "Package.swift: EasyKit from 1.0.0" grep -qF '.package(url: "https://github.com/S4kr0s/EasyKit.git", from: "1.0.0")' "$REPO/Package.swift"
check "Package.resolved: EasyKit pinned at 1.x, at least 1.0.0" test "$(plutil -extract pins json -o - "$REPO/Package.resolved" | python3 -c '
import json, sys
print(next(p["state"].get("version", "") for p in json.load(sys.stdin) if p["identity"] == "easykit"))' | grep -E '^1\.[0-9]+\.[0-9]+$')" != ""

# check-dependencies.sh: every pinned package must be readable without a token. A git stand-in answers
# ls-remote for the URLs listed in $PUBLIC_URLS and refuses the rest, and must get no credential helper.
new_checkout deps
cp "$REPO/Package.resolved" "$CHECKOUT/"
print -r -- '#!/bin/zsh
print -r -- "git $*" >> "$GIT_LOG"
[[ $* == *"credential.helper= "* && ${GIT_TERMINAL_PROMPT:-} == 0 ]] || exit 9
[[ $* == *" fetch -q --depth 1 "* ]] || exit 8
grep -qxF -- "${@[-1]}" "$MISSING_REVS" 2>/dev/null && exit 7
grep -qxF -- "${@[-2]}" "$PUBLIC_URLS"' > "$STUBS/git"
chmod +x "$STUBS/git"
export GIT_LOG=$ROOT/git.log PUBLIC_URLS=$ROOT/public.txt MISSING_REVS=$ROOT/missing.txt
print -l https://github.com/S4kr0s/EasyKit.git https://github.com/sparkle-project/Sparkle > "$PUBLIC_URLS"
run env GIT="$STUBS/git" scripts/check-dependencies.sh
check "dependencies: all public passes" test $STATUS -eq 0
check "dependencies: fetches every pin" test "$(grep -c ' fetch ' "$GIT_LOG")" -eq "$(grep -c '"location"' "$REPO/Package.resolved")"
check "dependencies: at its pinned revision" contains "$(<$GIT_LOG)" "$(plutil -extract pins.0.state.revision raw -o - "$REPO/Package.resolved")"
plutil -extract pins.0.state.revision raw -o - "$REPO/Package.resolved" > "$MISSING_REVS"
run env GIT="$STUBS/git" scripts/check-dependencies.sh
check "dependencies: a public repository without the pinned commit fails" test $STATUS -ne 0
check "dependencies: says which revision" contains "$OUTPUT" "cannot be read at $(<$MISSING_REVS)"
rm "$MISSING_REVS"
print -l https://github.com/sparkle-project/Sparkle > "$PUBLIC_URLS"
run env GIT="$STUBS/git" scripts/check-dependencies.sh
check "dependencies: a private EasyKit fails" test $STATUS -ne 0
check "dependencies: names it" contains "$OUTPUT" "S4kr0s/EasyKit.git cannot be read at"
rm "$CHECKOUT/Package.resolved"
run env GIT="$STUBS/git" scripts/check-dependencies.sh
check "dependencies: no Package.resolved fails" test $STATUS -ne 0

print "release script tests: $PASSED passed, $FAILED failed"
(( FAILED == 0 ))
