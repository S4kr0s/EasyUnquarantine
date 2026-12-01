#!/bin/zsh
# Publishes build/release as the GitHub Release for VERSION: the zip, appcast.xml (the Sparkle feed
# at releases/latest/download/appcast.xml) and the CHANGELOG notes. Needs gh with GH_TOKEN.
#   scripts/publish-release.sh            create the release (only inside release.yml)
#   scripts/publish-release.sh --dry-run  print the gh command instead
set -euo pipefail
cd "${0:A:h:h}"
DRY_RUN=0
case $# in
    0) ;;
    1) [[ $1 == --dry-run ]] || { print -u2 "publish-release: unknown option '$1' (only --dry-run)"; exit 2; }; DRY_RUN=1 ;;
    *) print -u2 "publish-release: too many arguments (only --dry-run)"; exit 2 ;;
esac
# The build-number check below holds only while no other release publishes at the same time, which
# release.yml's concurrency group ensures. A run started anywhere else would bypass that group.
(( DRY_RUN )) || [[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_WORKFLOW_REF:-} == S4kr0s/EasyUnquarantine/.github/workflows/release.yml@* ]] \
    || { print -u2 "publish-release: publishes only from the release workflow (push the tag); use --dry-run to check locally"; exit 1; }
VERSION=$(<VERSION) # read as build.sh reads it: only the trailing newline goes
[[ $VERSION =~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ]] \
    || { print -u2 "publish-release: VERSION must be MAJOR.MINOR.PATCH, got '$VERSION'"; exit 1; }
ZIP=build/release/EasyUnquarantine-$VERSION.zip
APPCAST=build/release/appcast.xml
for f in $ZIP $APPCAST; do
    [[ -f $f ]] || { print -u2 "publish-release: $f is missing; run ./build.sh --release first"; exit 1; }
done
# The feed must be well-formed, signed, and point at this version's zip, or installed copies never see it.
scripts/check-appcast.sh "$APPCAST" "$VERSION" "$ZIP"
# Only a notarized, stapled Developer ID build goes out: build.sh --release without notary credentials
# still writes a zip, and Gatekeeper would reject it on users' Macs.
# SPCTL and STAPLER name stand-ins for tests (a single path, which may contain spaces).
SPCTL=(${SPCTL:-spctl})
if [[ -n ${STAPLER:-} ]]; then STAPLER=("$STAPLER"); else STAPLER=(xcrun stapler); fi
UNZIPPED=$(mktemp -d)
trap 'rm -rf "$UNZIPPED" "${NOTES:-}"' EXIT
ditto -x -k "$ZIP" "$UNZIPPED"
"${STAPLER[@]}" validate "$UNZIPPED/EasyUnquarantine.app" >/dev/null 2>&1 \
    || { print -u2 "publish-release: $ZIP holds no stapled notarization ticket; build with notarization"; exit 1; }
ASSESS=$("${SPCTL[@]}" --assess --type execute -vv "$UNZIPPED/EasyUnquarantine.app" 2>&1) \
    && [[ $ASSESS == *"source=Notarized Developer ID"* ]] \
    || { print -u2 "publish-release: Gatekeeper does not accept $ZIP as notarized Developer ID: $ASSESS"; exit 1; }
# The released app must check the GitHub feed this release publishes, and be built from the tag's commit.
# The one repository this release goes to. --repo github.com/… below overrides GH_REPO, GH_HOST and
# gh's remote guessing; they are cleared as well so no gh call here goes anywhere else.
RELEASE_REPO=S4kr0s/EasyUnquarantine
unset GH_REPO GH_HOST
FEED=https://github.com/$RELEASE_REPO/releases/latest/download/appcast.xml
APP_PLIST=$UNZIPPED/EasyUnquarantine.app/Contents/Info.plist
[[ $(plutil -extract SUFeedURL raw -o - "$APP_PLIST" 2>/dev/null) == "$FEED" ]] \
    || { print -u2 "publish-release: $ZIP checks another feed than $FEED"; exit 1; }
TAG_COMMIT=$(git rev-parse -q --verify "refs/tags/v$VERSION^{commit}" 2>/dev/null) \
    || { print -u2 "publish-release: there is no tag v$VERSION"; exit 1; }
# Build numbers are commit counts, which a shallow clone gets wrong.
[[ $(git rev-parse --is-shallow-repository) == false ]] \
    || { print -u2 "publish-release: this is a shallow clone; build numbers need the full history (git fetch --unshallow)"; exit 1; }
# The commit a tag names on github.com, asked through GitHub's API (git's url.insteadOf rewrites could
# send ls-remote to a mirror instead); an annotated tag resolves to its commit.
# The ref must be refs/tags/<tag>: GitHub answers `commits/tags/<tag>` with a 422 error body, not a SHA.
github_commit() {
    local sha
    sha=$(gh api --hostname github.com "repos/$RELEASE_REPO/commits/refs/tags/$1" --jq .sha 2>/dev/null) || sha=
    [[ $sha =~ '^[0-9a-f]{40}$' ]] && print -r -- $sha
    return 0
}
# gh release create --verify-tag uses GitHub's tag, so it must be the commit built here.
REMOTE_TAG=$(github_commit "v$VERSION")
[[ $REMOTE_TAG == "$TAG_COMMIT" ]] \
    || { print -u2 "publish-release: $RELEASE_REPO's v$VERSION is '${REMOTE_TAG:-missing}', not the local tag's commit $TAG_COMMIT"; exit 1; }
[[ $(git rev-parse HEAD) == "$TAG_COMMIT" ]] \
    || { print -u2 "publish-release: HEAD is not v$VERSION; check out the tag and build from it"; exit 1; }
[[ $(plutil -extract CFBundleVersion raw -o - "$APP_PLIST" 2>/dev/null) == "$(git rev-list --count "$TAG_COMMIT")" ]] \
    || { print -u2 "publish-release: $ZIP's build number is not v$VERSION's commit count; it was built from another commit"; exit 1; }
# Sparkle offers only a higher build number, so this one must top every release already published on
# $RELEASE_REPO (a tag whose workflow failed never shipped, so it doesn't count).
PUBLISHED=$(gh api --hostname github.com --paginate "repos/$RELEASE_REPO/releases" --jq '.[] | select(.draft | not) | .tag_name') \
    || { print -u2 "publish-release: cannot list $RELEASE_REPO's releases"; exit 1; }
BUILD=$(git rev-list --count "$TAG_COMMIT")
for other in ${(f)PUBLISHED}; do
    [[ $other == "v$VERSION" ]] && continue
    other_commit=$(github_commit "$other")
    [[ -n $other_commit ]] || { print -u2 "publish-release: cannot resolve $RELEASE_REPO's release tag $other"; exit 1; }
    OTHER_BUILD=$(git rev-list --count "$other_commit" 2>/dev/null) \
        || { print -u2 "publish-release: $RELEASE_REPO's $other ($other_commit) is not in this clone; git fetch --tags first"; exit 1; }
    (( OTHER_BUILD < BUILD )) \
        || { print -u2 "publish-release: v$VERSION's build $BUILD is not above $other's build $OTHER_BUILD; Sparkle would not offer it"; exit 1; }
done
[[ $(plutil -extract EasyUnquarantineSourceCommit raw -o - "$APP_PLIST" 2>/dev/null) == "$TAG_COMMIT" ]] \
    || { print -u2 "publish-release: $ZIP was not built from v$VERSION's commit $TAG_COMMIT"; exit 1; }
# The notes go public, so they must be the tag's, not uncommitted edits.
git diff --quiet "$TAG_COMMIT" -- CHANGELOG.md \
    || { print -u2 "publish-release: CHANGELOG.md differs from v$VERSION's; publish the notes as tagged"; exit 1; }
NOTES=$(mktemp)
scripts/release-notes.sh "$VERSION" > "$NOTES"
[[ -s $NOTES ]] || { print -u2 "publish-release: CHANGELOG.md has no notes for $VERSION"; exit 1; }
# Uploaded as a draft first; the tag is checked again once the assets are up (it could move while the
# notes were prepared or the zip uploaded; --verify-tag only checks that it exists), and only then the
# draft is published. A moved tag leaves no release: the draft is deleted (the tag itself stays).
REPO_ARGS=(--repo "github.com/$RELEASE_REPO")
# The draft's title names this run, so cleanup deletes only the draft this run made; publishing sets the
# real title.
DRAFT_TITLE="EasyUnquarantine $VERSION (publishing, run ${GITHUB_RUN_ID:-local}.${GITHUB_RUN_ATTEMPT:-0}.$$)"
create=(gh release create "v$VERSION" "$ZIP" "$APPCAST" --title "$DRAFT_TITLE" --notes-file "$NOTES" --verify-tag $REPO_ARGS --draft)
# Publishing and deleting go to the draft's own API URL (its release id), never by tag: a release someone
# saves under the tag meanwhile is never published or deleted by this run.
API=(gh api --hostname github.com)
publish() { "${API[@]}" -X PATCH "$1" -F draft=false -f name="EasyUnquarantine $VERSION" -f make_latest=true >/dev/null }
if (( DRY_RUN )); then
    print -r -- "${(q-)create[@]}"
    print -r -- "${(q-)API[@]} -X PATCH repos/$RELEASE_REPO/releases/<this run's draft> -F draft=false -f name=${(q-):-EasyUnquarantine $VERSION} -f make_latest=true"
    cat "$NOTES"
    exit 0
fi
is_draft() { [[ $(gh release view "v$VERSION" $REPO_ARGS --json isDraft --jq .isDraft 2>/dev/null) == true ]] }
# A draft that is already there is someone's (a maintainer's notes, or a stopped run): never touched.
is_draft && { print -u2 "publish-release: $RELEASE_REPO already has a draft for v$VERSION; publish or delete it, then rerun"; exit 1; }
# Prints the API path of the draft this run created: the release under the tag that is a draft with this
# run's title. Title and URL come from one response, so the path is that release's, by id.
our_draft() {
    local r
    r=$(gh release view "v$VERSION" $REPO_ARGS --json isDraft,apiUrl,name --jq '"\(.isDraft) \(.apiUrl) \(.name)"' 2>/dev/null) || return 1
    [[ $r == "true "*" $DRAFT_TITLE" ]] || return 1
    r=${${r#true }%% *}
    [[ $r == https://api.github.com/repos/$RELEASE_REPO/releases/<-> ]] || return 1
    print -r -- ${r#https://api.github.com/}
}
# Deletes the draft this run created, never a published release or someone else's draft.
drop_draft() { local d; d=$(our_draft) || return 0; "${API[@]}" -X DELETE "$d" >/dev/null }
# A cancelled workflow (SIGINT, then SIGTERM) deletes this run's draft, so a rerun starts clean.
trap 'print -u2 "publish-release: cancelled; deleting this run'"'"'s draft"; drop_draft; exit 130' INT TERM
"${create[@]}" || { print -u2 "publish-release: gh release create failed; deleting its draft"; drop_draft; exit 1; }
DRAFT=$(our_draft) \
    || { print -u2 "publish-release: cannot find the draft this run created for v$VERSION (replaced or published meanwhile?); publishing nothing"; exit 1; }
if [[ $(github_commit "v$VERSION") != "$TAG_COMMIT" ]]; then
    print -u2 "publish-release: $RELEASE_REPO's v$VERSION moved while publishing; it is no longer $TAG_COMMIT. Deleting the draft."
    "${API[@]}" -X DELETE "$DRAFT" >/dev/null
    exit 1
fi
# A failed publish leaves no draft behind, so a rerun of the workflow starts clean.
# An error can also mean GitHub published it and the response was lost: only a release that is still a
# draft is deleted.
if ! publish "$DRAFT"; then
    if [[ $("${API[@]}" "$DRAFT" --jq .draft 2>/dev/null) == true ]]; then
        print -u2 "publish-release: publishing the draft failed; deleting it"
        "${API[@]}" -X DELETE "$DRAFT" >/dev/null
    else
        print -u2 "publish-release: the publish request failed, but v$VERSION is published (or could not be checked); check the release by hand, nothing deleted"
    fi
    exit 1
fi
