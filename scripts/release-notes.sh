#!/bin/zsh
# Prints the CHANGELOG.md section for one version ("## [1.0.0] - …"), without its heading
# and without leading or trailing blank lines.
#   scripts/release-notes.sh 1.0.0
set -euo pipefail
cd "${0:A:h:h}"
VERSION=${1:?usage: release-notes.sh <version>}
awk -v head="## [$VERSION]" '
    # Notes need a line with text: hidden HTML comments, subheadings (### Fixed), fence lines, lines with
    # nothing outside HTML tags (<div></div>; in a fence, tags are code and count; an autolink <https://…> shows), link reference definitions ([x]: url) and punctuation-only
    # lines (a --- rule) are no notes (shown stays 0). All of them are still printed around real notes.
    # A list item, fence or ATX heading line: never part of a paragraph.
    function block(s) { return s ~ /^ ? ? ?([-*+]|[0-9]+[.)])([ \t]|$)/ || fenceline(s) || s ~ /^ ? ? ?#+([ \t]|$)/ || s ~ /^ ? ? ?>/ || s ~ /^ ? ? ?(\*[ \t]*\*[ \t]*\*[* \t]*|_[ \t]*_[ \t]*_[_ \t]*)$/ }
    # A fence line: ~~~, or ``` with no backtick after its run (```x``` opens a paragraph with a code span).
    function fenceline(s) { if (s ~ /^ ? ? ?~~~/) return 1; if (s !~ /^ ? ? ?```/) return 0; sub(/^ *`+/, "", s); return s !~ /`/ }
    # Is line i part of an indented code block (indented 4+ columns, back to a blank line)?
    function code(i) { while (i >= 1 && line[i] ~ /^(    |\t)/) i--; return i < 1 || line[i] !~ /[^[:space:]]/ }
    function keep(hidden) { if (found) { line[++n] = $0; hid[n] = hidden } }
    # A heading inside an HTML comment block (a line starting with <!--, up to the line with -->) is a
    # hidden draft, not a section; fences there are not fences. An inline <!-- hides no heading.
    # A CRLF changelog: the CR is not part of the line (a fence or heading must still match).
    { sub(/\r$/, "") }
    comment { if (index($0, "-->")) comment = 0; keep(1); next }
    fence == "" && /^ ? ? ?<!--/ {
        if (!index(substr($0, index($0, "<!--") + 4), "-->")) comment = 1
        keep(1); next
    }
    # Raw HTML blocks (CommonMark types 1 and 6) hold no headings either: <pre>, <script>, <style> or
    # <textarea> up to its closing tag; <div>, <details>, <table> and the other block tags up to a blank
    # line. Their lines are notes, shown as they are.
    htmlend != "" {
        if (htmlend == "blank" ? $0 !~ /[^[:space:]]/ : index(tolower($0), htmlend)) htmlend = ""
        keep(); next
    }
    fence == "" && tolower($0) ~ /^ ? ? ?<(pre|script|style|textarea)([ \t>]|$)/ {
        t = tolower($0); sub(/^ *</, "", t); sub(/[ \t>].*/, "", t)
        if (!index(tolower($0), "</" t ">")) htmlend = "</" t ">"
        keep(); next
    }
    fence == "" && tolower($0) ~ /^ ? ? ?<\/?(address|article|aside|blockquote|body|center|details|dialog|dd|div|dl|dt|fieldset|figcaption|figure|footer|form|h[1-6]|header|hr|html|li|main|nav|ol|p|section|summary|table|tbody|td|th|thead|tr|ul)([ \t>]|\/?>|$)/ {
        htmlend = "blank"; keep(); next
    }
    # A heading inside a ``` or ~~~ fence is an example, not a section. A fence closes only with a line
    # that is just a run of its own character, at least as long (CommonMark), so ```` can hold ```.
    # Indented 4 spaces or more, a fence line is code, not a fence.
    match($0, /^ ? ? ?(```+|~~~+)/) {
        mark = substr($0, RSTART, RLENGTH); sub(/^ */, "", mark)
        # The info string of a backtick fence holds no backtick: ```x``` starts a paragraph with a code span.
        if (fence == "" && !(mark ~ /^`/ && substr($0, RSTART + RLENGTH) ~ /`/)) { fence = mark; keep(1); next }
        # mark is the whole leading run of the line, so only whitespace may follow it: "~~~ ~~~" is no closer.
        c = substr(fence, 1, 1); rest = substr($0, RSTART + RLENGTH)
        if (substr(mark, 1, 1) == c && length(mark) >= length(fence) && rest ~ /^[ \t]*$/) {
            fence = ""; keep(1); next
        }
    }
    fence != "" { keep(); if (found) fenced[n] = 1; next }
    # listind is the content column of the list item the lines belong to (0 outside a list): a line
    # indented to it continues the item, so a heading there is part of the item, not a section.
    /[^[:space:]]/ {
        lead = match($0, /[^ ]/) - 1
        if (match($0, /^ *([-*+]|[0-9]+[.)])([ \t]+|$)/)) listind = RLENGTH
        else if (lead < listind) listind = 0
    }
    # A heading may be indented up to 3 spaces (CommonMark); any # or ## heading ends the section.
    /^ ? ? ?##?([ \t]|$)/ && !(listind && lead >= listind) {
        if (found) exit
        # Spaces or tabs may follow the #s: compare as "## [x.y.z]".
        h = $0; sub(/^ */, "", h); sub(/[ \t]+#+[ \t]*$/, "", h); sub(/[ \t]+$/, "", h); if (h ~ /^##[ \t]/) { sub(/^##[ \t]+/, "", h); h = "## " h }
        # Exactly "## [x.y.z]" or "## [x.y.z] - date"; "## [x.y.z]draft" is another heading.
        if (h == head || index(h, head " - ") == 1) found = 1
        next
    }
    # A Setext heading (a paragraph underlined with = or -) ends the section too; its whole paragraph
    # (every line back to a blank, hidden, list, fence or heading line) is the heading, not notes.
    # Under a list item, a fence, an ATX heading (### Fixed) or a blank line, --- is a rule, not an
    # underline. A line indented 4+ columns after a blank is indented code: --- under it is a rule too.
    # A paragraph that continues a list item (no blank line between) belongs to it: --- is a rule there.
    found && n && /^ ? ? ?(=+|-+)[ \t]*$/ && line[n] ~ /[^[:space:]]/ && !hid[n] && !block(line[n]) &&
        !(line[n] ~ /^(    |\t)/ && code(n)) {
        j = n; while (j && line[j] ~ /[^[:space:]]/ && !hid[j] && !block(line[j])) j--
        if (!(j && line[j] ~ /^ ? ? ?([-*+]|[0-9]+[.)])([ \t]|$)/)) { n = j; exit }
    }
    found { keep() }
    END {
        # dest: the line before was "[x]:" with its URL on this line. title: the line before ended a link
        # definition ([x]: url, or its URL line), so "…", '…' or (…) starting here is its title, which may
        # run over several lines (open: its closing character) but not past a blank line: an unclosed
        # "title" is a paragraph, so notes.
        for (i = 1; i <= n; i++) {
            if (line[i] !~ /[^[:space:]]/) { if (open != "") shown = 1; open = ""; title = dest = 0; continue }
            if (!first) first = i; last = i
            if (open != "") { if (index(line[i], open)) open = ""; title = dest = 0; continue }
            t = line[i]; if (!fenced[i]) { gsub(/<[A-Za-z][A-Za-z0-9.+-]+:[^ <>]*>/, "link", t); gsub(/<[^ <>@]+@[A-Za-z0-9][^ <>@]*>/, "mail", t); gsub(/<[^>]*>/, "", t) }
            # In a fence every line is code that shows: "# comment" is no heading, "[x]:" no definition.
            def = !fenced[i] && line[i] ~ /^ ? ? ?\[([^]\\]|\\.)+\]:/
            ttl = title && !fenced[i] && line[i] ~ /^[ \t]*("[^"]*"|\x27[^\x27]*\x27|\([^)]*\))[ \t]*$/
            if (title && !ttl && !fenced[i] && match(line[i], /^[ \t]*["\x27(]/)) {
                c = substr(line[i], RLENGTH, 1); c = c == "(" ? ")" : c
                if (!index(substr(line[i], RLENGTH + 1), c)) { open = c; title = dest = 0; continue }
            }
            if (!hid[i] && (fenced[i] || line[i] !~ /^ ? ? ?#+([ \t]|$)/) && !def && !dest && !ttl && t ~ /[^[:space:][:punct:]]/) shown = 1
            title = (def && line[i] !~ /\]:[ \t]*$/) || dest
            dest = def && line[i] ~ /\]:[ \t]*$/
        }
        if (open != "") shown = 1
        for (i = first; shown && i <= last; i++) print line[i]
    }
' CHANGELOG.md
