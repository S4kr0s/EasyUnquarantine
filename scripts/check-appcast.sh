#!/bin/zsh
# Checks a Sparkle appcast before it ships, the way installed copies will read it: well-formed XML with
# one item for this version's zip whose build and version match the app in the zip (Sparkle compares
# the build), that asks for no more than the app's LSMinimumSystemVersion and sets no other Sparkle
# condition that could hide the update, whose length is the zip's size, and whose Sparkle-namespace
# EdDSA signature verifies against the app's SUPublicEDKey (and the expected key, when given).
#   scripts/check-appcast.sh <appcast.xml> <version> <zip> [<expected public key, base64>]
set -euo pipefail
appcast=$1 version=$2 zip=$3 expected_key=${4:-}
here=${0:A:h}
NS=http://www.andymatuschak.org/xml-namespaces/sparkle
url="https://github.com/S4kr0s/EasyUnquarantine/releases/download/v$version/EasyUnquarantine-$version.zip"
fail() { print -u2 "check-appcast: $appcast $*"; exit 1; }
xmllint --noout "$appcast" 2>/dev/null || fail "is not well-formed XML"
# xmllint only warns on an undeclared prefix, which Sparkle's parser rejects; any message fails here.
[[ -z $(xmllint --noout "$appcast" 2>&1) ]] || fail "has XML namespace errors"
# generate_appcast writes UTF-8; UTF-16 or UTF-32 (NUL bytes) would hide a DOCTYPE from the check below.
[[ $(tr -d '\000' < "$appcast" | wc -c) == $(wc -c < "$appcast") ]] || fail "must be UTF-8"
# Entities could add elements the checks below don't see; generate_appcast writes neither a DTD nor PIs.
! grep -q '<!DOCTYPE\|<!ENTITY' "$appcast" || fail "has a DOCTYPE or entity declarations"
xpath() { xmllint --xpath "$1" "$appcast" 2>/dev/null || true; }
[[ $(xpath "count(//processing-instruction())") == 0 ]] || fail "has processing instructions"
enclosure="/rss/channel/item/enclosure[@url='$url']"
# By name(), like Sparkle: an <enclosure> in a default namespace is still an enclosure to Sparkle.
[[ $(xpath "count(//*[name()='item'])") == 1 && $(xpath "count(//*[name()='enclosure'])") == 1 ]] \
    || fail "must hold exactly one item with one enclosure (this release), so nothing unverified is offered"
[[ $(xpath "count($enclosure)") == 1 ]] || fail "does not have exactly one enclosure for EasyUnquarantine-$version.zip"
# Sparkle matches names literally ("sparkle:version"), whatever namespace a prefix is bound to, so names
# are checked as written (name()) and the sparkle prefix must also be bound to Sparkle's namespace.
sparkle_attr="(name()='sparkle:edSignature' and namespace-uri()='$NS')"
sig=$(xpath "string($enclosure/@*[$sparkle_attr])")
# Sparkle prefers version attributes on the enclosure over the item's elements; only the signature may be there.
[[ $(xpath "count($enclosure/@*[not(name()='url' or name()='length' or name()='type' or $sparkle_attr)])") == 0 ]] \
    || fail "has attributes other than url, length, type and sparkle:edSignature on the enclosure (Sparkle prefers any version there)"
[[ -n ${sig// /} ]] || fail "has no EdDSA signature on the EasyUnquarantine-$version.zip enclosure"
plist=$(mktemp)
trap 'rm -f "$plist"' EXIT
unzip -p "$zip" EasyUnquarantine.app/Contents/Info.plist > "$plist" 2>/dev/null || true
app_plist() { plutil -extract "$1" raw -o - "$plist" 2>/dev/null || true; }
key=$(app_plist SUPublicEDKey) build=$(app_plist CFBundleVersion) short=$(app_plist CFBundleShortVersionString)
minos=$(app_plist LSMinimumSystemVersion)
[[ -n $key && -n $build ]] || fail "describes $zip, which has no EasyUnquarantine.app with SUPublicEDKey and CFBundleVersion"
[[ -z $expected_key || $key == "$expected_key" ]] || fail "describes an app whose SUPublicEDKey is not $expected_key"
[[ $short == "$version" ]] || fail "describes an app whose version is '$short', not $version"
item="/rss/channel/item[enclosure/@url='$url']"
[[ $(xpath "string($item/*[name()='sparkle:version' and namespace-uri()='$NS'])") == "$build" ]] \
    || fail "does not give the app's build $build as sparkle:version"
[[ $(xpath "string($item/*[name()='sparkle:shortVersionString' and namespace-uri()='$NS'])") == "$version" ]] \
    || fail "does not give $version as sparkle:shortVersionString"
# Sparkle skips an item whose conditions the Mac doesn't meet, so only these may appear, and the
# minimum system must be the app's own (what generate_appcast copies from LSMinimumSystemVersion);
# generate_appcast also writes hardwareRequirements arm64 for this Apple Silicon-only binary.
# Sparkle shows release notes from these when it offers the update; they could load another host.
[[ $(xpath "count($item/*[name()='description' or name()='sparkle:releaseNotesLink' or name()='sparkle:fullReleaseNotesLink'])") == 0 ]] \
    || fail "has release notes (description or releaseNotesLink), which Sparkle would load from wherever they point"
sparkle_child="$item/*[namespace-uri()='$NS' or starts-with(name(), 'sparkle:')]"
allowed="namespace-uri()='$NS' and (name()='sparkle:version' or name()='sparkle:shortVersionString'"
allowed+=" or name()='sparkle:minimumSystemVersion' or (name()='sparkle:hardwareRequirements' and normalize-space()='arm64'))"
[[ $(xpath "count(${sparkle_child}[not($allowed)])") == 0 ]] \
    || fail "sets a Sparkle condition other than version, shortVersionString, minimumSystemVersion and hardwareRequirements arm64"
for name in version shortVersionString minimumSystemVersion hardwareRequirements; do
    [[ $(xpath "count(${sparkle_child}[name()='sparkle:$name'])") -le 1 ]] || fail "gives sparkle:$name more than once"
done
[[ -n $minos ]] || fail "describes an app without LSMinimumSystemVersion"
item_minos=$(xpath "string(${sparkle_child}[name()='sparkle:minimumSystemVersion'])")
[[ -z $item_minos || $item_minos == "$minos" ]] \
    || fail "requires macOS $item_minos, not the app's minimum $minos"
size=$(stat -f %z "$zip")
[[ $size -gt 0 ]] || fail "describes an empty zip ($zip)"
[[ $(xpath "string($enclosure/@length)") == "$size" ]] || fail "gives a length that is not the zip's size ($size)"
swift "$here/verify-ed25519.swift" "$key" "$zip" "$sig" \
    || fail "has a signature that does not verify against SUPublicEDKey $key"
