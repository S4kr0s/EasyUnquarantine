# Body of the "Remove Quarantine" Finder Quick Action (Run Shell Script, zsh, input as arguments).
# build.sh embeds this file into the workflow.
ok=(); fail=()
for f in "$@"; do
  if /usr/bin/xattr -dr com.apple.quarantine "$f" 2>/dev/null; then ok+=("${f:t}"); else fail+=("$f"); fi
done
if (( ${#fail} )); then
  # Items not owned by this user (e.g. installed by root): retry with admin rights.
  for f in "${fail[@]}"; do
    if /usr/bin/osascript -e 'on run argv' -e 'do shell script "/usr/bin/xattr -dr com.apple.quarantine " & quoted form of (item 1 of argv) with administrator privileges' -e 'end run' "$f" >/dev/null 2>&1; then
      ok+=("${f:t}"); fail=("${(@)fail:#$f}")
    fi
  done
fi
msg="Removed: ${(j:, :)ok}"
(( ${#fail} )) && msg="$msg — Failed: ${(j:, :)${fail[@]:t}}"
/usr/bin/osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Unquarantine"' -e 'end run' "$msg"
