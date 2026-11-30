#!/bin/zsh
# Fails unless every repository Package.resolved pins can be read without a token, at its pinned revision. The release runner
# resolves packages with no credentials, so a private dependency (EasyKit is private until it is
# published) would fail the release halfway, after signing.
#   scripts/check-dependencies.sh
# Test hook: GIT (replaces git; one path).
set -euo pipefail
cd "${0:A:h:h}"
GIT=${GIT:-git}
[[ -f Package.resolved ]] || { print -u2 "check-dependencies: Package.resolved is missing"; exit 1; }
urls=(${(f)"$(plutil -extract pins json -o - Package.resolved | python3 -c '
import json, sys
for pin in json.load(sys.stdin):
    print(pin["location"], pin["state"]["revision"])
')"})
(( ${#urls} )) || { print -u2 "check-dependencies: Package.resolved pins nothing"; exit 1; }
failed=0 n=0
SCRATCH=$(mktemp -d)
trap 'rm -rf "$SCRATCH"' EXIT
for pin in $urls; do
    url=${pin% *} rev=${pin##* }
    # No credential helper and no prompt: what an anonymous runner would get. The pinned commit itself
    # is fetched, as SwiftPM will: a readable repository that lost that commit fails here too.
    repo=$SCRATCH/$(( ++n )).git
    git init -q --bare "$repo"
    if GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false "$GIT" -c credential.helper= --git-dir="$repo" \
        fetch -q --depth 1 "$url" "$rev" >/dev/null 2>&1; then
        echo "check-dependencies: $url is readable at $rev"
    else
        print -u2 "check-dependencies: $url cannot be read at $rev without a token; make it public (and keep that commit) before releasing"
        failed=1
    fi
done
exit $failed
