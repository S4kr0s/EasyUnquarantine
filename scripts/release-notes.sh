#!/bin/zsh
# Prints the CHANGELOG.md section for one version ("## [1.0.0] - …"), without heading or outer blanks.
set -euo pipefail
cd "${0:A:h:h}"
VERSION=${1:?usage: release-notes.sh <version>}
awk -v head="## [$VERSION]" '
    function block(s) { return s ~ /^ ? ? ?([-*+]|[0-9]+[.)])([ \t]|$)/ || fenceline(s) || s ~ /^ ? ? ?#+([ \t]|$)/ || s ~ /^ ? ? ?>/ || s ~ /^ ? ? ?(\*[ \t]*\*[ \t]*\*[* \t]*|_[ \t]*_[ \t]*_[_ \t]*)$/ }
    function fenceline(s) { if (s ~ /^ ? ? ?~~~/) return 1; if (s !~ /^ ? ? ?```/) return 0; sub(/^ *`+/, "", s); return s !~ /`/ }
    function code(i) { while (i >= 1 && line[i] ~ /^(    |\t)/) i--; return i < 1 || line[i] !~ /[^[:space:]]/ }
    function keep(hidden) { if (found) { line[++n] = $0; hid[n] = hidden } }
    { sub(/\r$/, "") }
    comment { if (index($0, "-->")) comment = 0; keep(1); next }
    fence == "" && /^ ? ? ?<!--/ { if (!index(substr($0, index($0, "<!--") + 4), "-->")) comment = 1; keep(1); next }
    htmlend != "" { if (htmlend == "blank" ? $0 !~ /[^[:space:]]/ : index(tolower($0), htmlend)) htmlend = ""; keep(); next }
    fence == "" && tolower($0) ~ /^ ? ? ?<(pre|script|style|textarea)([ \t>]|$)/ { t = tolower($0); sub(/^ *</, "", t); sub(/[ \t>].*/, "", t); if (!index(tolower($0), "</" t ">")) htmlend = "</" t ">"; keep(); next }
    fence == "" && tolower($0) ~ /^ ? ? ?<\/?(address|article|aside|blockquote|body|center|details|dialog|dd|div|dl|dt|fieldset|figcaption|figure|footer|form|h[1-6]|header|hr|html|li|main|nav|ol|p|section|summary|table|tbody|td|th|thead|tr|ul)([ \t>]|\/?>|$)/ { htmlend = "blank"; keep(); next }
    match($0, /^ ? ? ?(```+|~~~+)/) {
        mark = substr($0, RSTART, RLENGTH); sub(/^ */, "", mark)
        if (fence == "" && !(mark ~ /^`/ && substr($0, RSTART + RLENGTH) ~ /`/)) { fence = mark; keep(1); next }
        c = substr(fence, 1, 1); rest = substr($0, RSTART + RLENGTH)
        if (substr(mark, 1, 1) == c && length(mark) >= length(fence) && rest ~ /^[ \t]*$/) { fence = ""; keep(1); next }
    }
    fence != "" { keep(); if (found) fenced[n] = 1; next }
    /[^[:space:]]/ { lead = match($0, /[^ ]/) - 1; if (match($0, /^ *([-*+]|[0-9]+[.)])([ \t]+|$)/)) listind = RLENGTH; else if (lead < listind) listind = 0 }
    /^ ? ? ?##?([ \t]|$)/ && !(listind && lead >= listind) {
        if (found) exit
        h = $0; sub(/^ */, "", h); sub(/[ \t]+#+[ \t]*$/, "", h); sub(/[ \t]+$/, "", h); if (h ~ /^##[ \t]/) { sub(/^##[ \t]+/, "", h); h = "## " h }
        if (h == head || index(h, head " - ") == 1) found = 1; next
    }
    found && n && /^ ? ? ?(=+|-+)[ \t]*$/ && line[n] ~ /[^[:space:]]/ && !hid[n] && !block(line[n]) && !(line[n] ~ /^(    |\t)/ && code(n)) {
        j = n; while (j && line[j] ~ /[^[:space:]]/ && !hid[j] && !block(line[j])) j--
        if (!(j && line[j] ~ /^ ? ? ?([-*+]|[0-9]+[.)])([ \t]|$)/)) { n = j; exit }
    }
    found { keep() }
    END {
        for (i = 1; i <= n; i++) {
            if (line[i] !~ /[^[:space:]]/) { if (open != "") shown = 1; open = ""; title = dest = 0; continue }
            if (!first) first = i; last = i
            if (open != "") { if (index(line[i], open)) open = ""; title = dest = 0; continue }
            t = line[i]; if (!fenced[i]) { gsub(/<[A-Za-z][A-Za-z0-9.+-]+:[^ <>]*>/, "link", t); gsub(/<[^ <>@]+@[A-Za-z0-9][^ <>@]*>/, "mail", t); gsub(/<[^>]*>/, "", t) }
            def = !fenced[i] && line[i] ~ /^ ? ? ?\[([^]\\]|\\.)+\]:/
            ttl = title && !fenced[i] && line[i] ~ /^[ \t]*("[^"]*"|\x27[^\x27]*\x27|\([^)]*\))[ \t]*$/
            if (title && !ttl && !fenced[i] && match(line[i], /^[ \t]*["\x27(]/)) { c = substr(line[i], RLENGTH, 1); c = c == "(" ? ")" : c; if (!index(substr(line[i], RLENGTH + 1), c)) { open = c; title = dest = 0; continue } }
            if (!hid[i] && (fenced[i] || line[i] !~ /^ ? ? ?#+([ \t]|$)/) && !def && !dest && !ttl && t ~ /[^[:space:][:punct:]]/) shown = 1
            title = (def && line[i] !~ /\]:[ \t]*$/) || dest; dest = def && line[i] ~ /\]:[ \t]*$/
        }
        if (open != "") shown = 1; for (i = first; shown && i <= last; i++) print line[i]
    }
' CHANGELOG.md
