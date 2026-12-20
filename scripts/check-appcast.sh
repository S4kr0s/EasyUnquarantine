#!/bin/zsh
# Validates a Sparkle appcast against the shipped zip and SUPublicEDKey.
#   scripts/check-appcast.sh <appcast.xml> <version> <zip> [<expected public key, base64>]
set -euo pipefail
appcast=$1 version=$2 zip=$3 expected_key=${4:-} here=${0:A:h}
NS=http://www.andymatuschak.org/xml-namespaces/sparkle
url="https://github.com/S4kr0s/EasyUnquarantine/releases/download/v$version/EasyUnquarantine-$version.zip"
fail() { print -u2 "check-appcast: $appcast $*"; exit 1; }
xpath() { xmllint --xpath "$1" "$appcast" 2>/dev/null || true; }

xmllint --noout "$appcast" 2>/dev/null || fail "is not well-formed XML"
[[ -z $(xmllint --noout "$appcast" 2>&1) ]] || fail "has XML namespace errors"
[[ $(tr -d '\000' < "$appcast" | wc -c) == $(wc -c < "$appcast") ]] || fail "must be UTF-8"
! grep -q '<!DOCTYPE\|<!ENTITY' "$appcast" || fail "has a DOCTYPE or entity declarations"
[[ $(xpath "count(//processing-instruction())") == 0 ]] || fail "has processing instructions"
enclosure="/rss/channel/item/enclosure[@url='$url']"
[[ $(xpath "count(//*[name()='item'])") == 1 && $(xpath "count(//*[name()='enclosure'])") == 1 ]] || fail "must hold exactly one item with one enclosure (this release), so nothing unverified is offered"
[[ $(xpath "count($enclosure)") == 1 ]] || fail "does not have exactly one enclosure for EasyUnquarantine-$version.zip"
sparkle_attr="(name()='sparkle:edSignature' and namespace-uri()='$NS')"
sig=$(xpath "string($enclosure/@*[$sparkle_attr])")
[[ $(xpath "count($enclosure/@*[not(name()='url' or name()='length' or name()='type' or $sparkle_attr)])") == 0 ]] || fail "has attributes other than url, length, type and sparkle:edSignature on the enclosure (Sparkle prefers any version there)"
[[ -n ${sig// /} ]] || fail "has no EdDSA signature on the EasyUnquarantine-$version.zip enclosure"

plist=$(mktemp); trap 'rm -f "$plist"' EXIT
unzip -p "$zip" EasyUnquarantine.app/Contents/Info.plist > "$plist" 2>/dev/null || true
app_plist() { plutil -extract "$1" raw -o - "$plist" 2>/dev/null || true; }
key=$(app_plist SUPublicEDKey) build=$(app_plist CFBundleVersion) short=$(app_plist CFBundleShortVersionString) minos=$(app_plist LSMinimumSystemVersion)
[[ -n $key && -n $build ]] || fail "describes $zip, which has no EasyUnquarantine.app with SUPublicEDKey and CFBundleVersion"
[[ -z $expected_key || $key == "$expected_key" ]] || fail "describes an app whose SUPublicEDKey is not $expected_key"
[[ $short == "$version" ]] || fail "describes an app whose version is '$short', not $version"
item="/rss/channel/item[enclosure/@url='$url']"
[[ $(xpath "string($item/*[name()='sparkle:version' and namespace-uri()='$NS'])") == "$build" ]] || fail "does not give the app's build $build as sparkle:version"
[[ $(xpath "string($item/*[name()='sparkle:shortVersionString' and namespace-uri()='$NS'])") == "$version" ]] || fail "does not give $version as sparkle:shortVersionString"
[[ $(xpath "count($item/*[name()='description' or name()='sparkle:releaseNotesLink' or name()='sparkle:fullReleaseNotesLink'])") == 0 ]] || fail "has release notes (description or releaseNotesLink), which Sparkle would load from wherever they point"
sc="$item/*[namespace-uri()='$NS' or starts-with(name(), 'sparkle:')]"
allowed="namespace-uri()='$NS' and (name()='sparkle:version' or name()='sparkle:shortVersionString' or name()='sparkle:minimumSystemVersion' or (name()='sparkle:hardwareRequirements' and normalize-space()='arm64'))"
[[ $(xpath "count(${sc}[not($allowed)])") == 0 ]] || fail "sets a Sparkle condition other than version, shortVersionString, minimumSystemVersion and hardwareRequirements arm64"
for name in version shortVersionString minimumSystemVersion hardwareRequirements; do
    [[ $(xpath "count(${sc}[name()='sparkle:$name'])") -le 1 ]] || fail "gives sparkle:$name more than once"
done
[[ -n $minos ]] || fail "describes an app without LSMinimumSystemVersion"
item_minos=$(xpath "string(${sc}[name()='sparkle:minimumSystemVersion'])")
[[ -z $item_minos || $item_minos == "$minos" ]] || fail "requires macOS $item_minos, not the app's minimum $minos"
size=$(stat -f %z "$zip"); [[ $size -gt 0 ]] || fail "describes an empty zip ($zip)"
[[ $(xpath "string($enclosure/@length)") == "$size" ]] || fail "gives a length that is not the zip's size ($size)"
swift "$here/verify-ed25519.swift" "$key" "$zip" "$sig" || fail "has a signature that does not verify against SUPublicEDKey $key"
