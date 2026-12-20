#!/bin/zsh
# Publishes build/release as the GitHub Release for VERSION (zip, appcast.xml, CHANGELOG notes).
set -euo pipefail
cd "${0:A:h:h}"
die() { print -u2 "publish-release: $*"; exit 1; }
DRY_RUN=0
case $# in 0) ;; 1) [[ $1 == --dry-run ]] || { print -u2 "publish-release: unknown option '$1' (only --dry-run)"; exit 2; }; DRY_RUN=1 ;; *) print -u2 "publish-release: too many arguments (only --dry-run)"; exit 2 ;; esac
(( DRY_RUN )) || [[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_WORKFLOW_REF:-} == S4kr0s/EasyUnquarantine/.github/workflows/release.yml@* ]] || die "publishes only from the release workflow (push the tag); use --dry-run to check locally"
VERSION=$(<VERSION); [[ $VERSION =~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ]] || die "VERSION must be MAJOR.MINOR.PATCH, got '$VERSION'"
ZIP=build/release/EasyUnquarantine-$VERSION.zip APPCAST=build/release/appcast.xml
for f in $ZIP $APPCAST; do [[ -f $f ]] || die "$f is missing; run ./build.sh --release first"; done
scripts/check-appcast.sh "$APPCAST" "$VERSION" "$ZIP"

SPCTL=(${SPCTL:-spctl}); if [[ -n ${STAPLER:-} ]]; then STAPLER=("$STAPLER"); else STAPLER=(xcrun stapler); fi
UNZIPPED=$(mktemp -d); trap 'rm -rf "$UNZIPPED" "${NOTES:-}"' EXIT; ditto -x -k "$ZIP" "$UNZIPPED"
"${STAPLER[@]}" validate "$UNZIPPED/EasyUnquarantine.app" >/dev/null 2>&1 || die "$ZIP holds no stapled notarization ticket; build with notarization"
ASSESS=$("${SPCTL[@]}" --assess --type execute -vv "$UNZIPPED/EasyUnquarantine.app" 2>&1) && [[ $ASSESS == *"source=Notarized Developer ID"* ]] || die "Gatekeeper does not accept $ZIP as notarized Developer ID: $ASSESS"

RELEASE_REPO=S4kr0s/EasyUnquarantine; unset GH_REPO GH_HOST
FEED=https://github.com/$RELEASE_REPO/releases/latest/download/appcast.xml APP_PLIST=$UNZIPPED/EasyUnquarantine.app/Contents/Info.plist
[[ $(plutil -extract SUFeedURL raw -o - "$APP_PLIST" 2>/dev/null) == "$FEED" ]] || die "$ZIP checks another feed than $FEED"
TAG_COMMIT=$(git rev-parse -q --verify "refs/tags/v$VERSION^{commit}" 2>/dev/null) || die "there is no tag v$VERSION"
[[ $(git rev-parse --is-shallow-repository) == false ]] || die "this is a shallow clone; build numbers need the full history (git fetch --unshallow)"
github_commit() { local s=$(gh api --hostname github.com "repos/$RELEASE_REPO/commits/refs/tags/$1" --jq .sha 2>/dev/null || true); [[ $s =~ '^[0-9a-f]{40}$' ]] && print -r -- $s; return 0; }
REMOTE_TAG=$(github_commit "v$VERSION")
[[ $REMOTE_TAG == "$TAG_COMMIT" ]] || die "$RELEASE_REPO's v$VERSION is '${REMOTE_TAG:-missing}', not the local tag's commit $TAG_COMMIT"
[[ $(git rev-parse HEAD) == "$TAG_COMMIT" ]] || die "HEAD is not v$VERSION; check out the tag and build from it"
BUILD=$(git rev-list --count "$TAG_COMMIT")
[[ $(plutil -extract CFBundleVersion raw -o - "$APP_PLIST" 2>/dev/null) == "$BUILD" ]] || die "$ZIP's build number is not v$VERSION's commit count; it was built from another commit"
PUBLISHED=$(gh api --hostname github.com --paginate "repos/$RELEASE_REPO/releases" --jq '.[] | select(.draft | not) | .tag_name') || die "cannot list $RELEASE_REPO's releases"
for other in ${(f)PUBLISHED}; do
    [[ $other == "v$VERSION" ]] && continue
    other_commit=$(github_commit "$other"); [[ -n $other_commit ]] || die "cannot resolve $RELEASE_REPO's release tag $other"
    OTHER_BUILD=$(git rev-list --count "$other_commit" 2>/dev/null) || die "$RELEASE_REPO's $other ($other_commit) is not in this clone; git fetch --tags first"
    (( OTHER_BUILD < BUILD )) || die "v$VERSION's build $BUILD is not above $other's build $OTHER_BUILD; Sparkle would not offer it"
done
[[ $(plutil -extract EasyUnquarantineSourceCommit raw -o - "$APP_PLIST" 2>/dev/null) == "$TAG_COMMIT" ]] || die "$ZIP was not built from v$VERSION's commit $TAG_COMMIT"
git diff --quiet "$TAG_COMMIT" -- CHANGELOG.md || die "CHANGELOG.md differs from v$VERSION's; publish the notes as tagged"
NOTES=$(mktemp); scripts/release-notes.sh "$VERSION" > "$NOTES"; [[ -s $NOTES ]] || die "CHANGELOG.md has no notes for $VERSION"

REPO_ARGS=(--repo "github.com/$RELEASE_REPO") API=(gh api --hostname github.com)
DRAFT_TITLE="EasyUnquarantine $VERSION (publishing, run ${GITHUB_RUN_ID:-local}.${GITHUB_RUN_ATTEMPT:-0}.$$)"
create=(gh release create "v$VERSION" "$ZIP" "$APPCAST" --title "$DRAFT_TITLE" --notes-file "$NOTES" --verify-tag $REPO_ARGS --draft)
publish() { "${API[@]}" -X PATCH "$1" -F draft=false -f name="EasyUnquarantine $VERSION" -f make_latest=true >/dev/null }
if (( DRY_RUN )); then
    print -r -- "${(q-)create[@]}"
    print -r -- "${(q-)API[@]} -X PATCH repos/$RELEASE_REPO/releases/<this run's draft> -F draft=false -f name=${(q-):-EasyUnquarantine $VERSION} -f make_latest=true"
    cat "$NOTES"; exit 0
fi
[[ $(gh release view "v$VERSION" $REPO_ARGS --json isDraft --jq .isDraft 2>/dev/null) == true ]] && die "$RELEASE_REPO already has a draft for v$VERSION; publish or delete it, then rerun"
our_draft() {
    local r=$(gh release view "v$VERSION" $REPO_ARGS --json isDraft,apiUrl,name --jq '"\(.isDraft) \(.apiUrl) \(.name)"' 2>/dev/null) || return 1
    [[ $r == "true "*" $DRAFT_TITLE" ]] || return 1; r=${${r#true }%% *}
    [[ $r == https://api.github.com/repos/$RELEASE_REPO/releases/<-> ]] || return 1; print -r -- ${r#https://api.github.com/}
}
drop_draft() { local d; d=$(our_draft) || return 0; "${API[@]}" -X DELETE "$d" >/dev/null }
trap 'print -u2 "publish-release: cancelled; deleting this run'"'"'s draft"; drop_draft; exit 130' INT TERM
"${create[@]}" || { print -u2 "publish-release: gh release create failed; deleting its draft"; drop_draft; exit 1; }
DRAFT=$(our_draft) || die "cannot find the draft this run created for v$VERSION (replaced or published meanwhile?); publishing nothing"
if [[ $(github_commit "v$VERSION") != "$TAG_COMMIT" ]]; then
    print -u2 "publish-release: $RELEASE_REPO's v$VERSION moved while publishing; it is no longer $TAG_COMMIT. Deleting the draft."; "${API[@]}" -X DELETE "$DRAFT" >/dev/null; exit 1
fi
if ! publish "$DRAFT"; then
    if [[ $("${API[@]}" "$DRAFT" --jq .draft 2>/dev/null) == true ]]; then print -u2 "publish-release: publishing the draft failed; deleting it"; "${API[@]}" -X DELETE "$DRAFT" >/dev/null
    else print -u2 "publish-release: the publish request failed, but v$VERSION is published (or could not be checked); check the release by hand, nothing deleted"; fi
    exit 1
fi
