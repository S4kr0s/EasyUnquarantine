#!/bin/zsh
# Fails unless the tag being released matches VERSION and CHANGELOG.md has notes for it.
#   scripts/release-check.sh v1.0.0
set -euo pipefail
cd "${0:A:h:h}"
TAG=${1:?usage: release-check.sh <tag>}
VERSION=$(<VERSION) # read as build.sh reads it: only the trailing newline goes
[[ $VERSION =~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ]] \
    || { print -u2 "release-check: VERSION must be MAJOR.MINOR.PATCH, got '$VERSION'"; exit 1; }
[[ $TAG == v$VERSION ]] || { print -u2 "release-check: tag $TAG does not match VERSION $VERSION (expected v$VERSION)"; exit 1; }
[[ -n $(scripts/release-notes.sh "$VERSION") ]] || { print -u2 "release-check: CHANGELOG.md has no notes for $VERSION"; exit 1; }
echo "release-check: $TAG matches VERSION and has release notes"
