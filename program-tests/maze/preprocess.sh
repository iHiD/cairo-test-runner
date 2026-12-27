#!/usr/bin/env sh

# Cairo gives a function no way to learn the line it was called from.
# So each of the library's functions has a twin that takes the line, such as
# move_at(line), and this script rewrites each call in the student's code to
# call the twin: move() on line 7 becomes move_at(7).

# Arguments:
# $1: the folder that holds a copy of the program's Cairo files, which is changed in place

# Example:
# sh preprocess.sh path/to/program/src

cd "$1" || exit 1

# The library's functions are the ones that have a twin.
names=$(sed -n 's/^pub fn \([A-Za-z0-9_]*\)_at(line: u32.*/\1/p' ./*.cairo | sort -u | tr '\n' ' ')
[ -n "${names}" ] || exit 0

for file in ./*.cairo; do
    if [ "${file}" = ./interop.cairo ] || grep -q '^pub fn [A-Za-z0-9_]*_at(line: u32' "${file}"; then
        continue
    fi

    awk -v names="${names}" '
        function is_word(char) { return char ~ /[A-Za-z0-9_]/ }

        # Rewrites every use of name in text, and leaves the text of a comment as it is.
        function rewrite(text, name, importing,    out, rest, at, before, after, comment) {
            comment = index(text, "//")
            if (comment > 0) {
                rest = substr(text, comment)
                text = substr(text, 1, comment - 1)
            } else {
                rest = ""
            }

            out = ""
            while ((at = index(text, name)) > 0) {
                before = at > 1 ? substr(text, at - 1, 1) : ""
                after = substr(text, at + length(name))
                out = out substr(text, 1, at - 1)
                text = after

                if (is_word(before) || is_word(substr(after, 1, 1))) {
                    out = out name
                } else if (importing) {
                    # `use crate::maze::move as go;` keeps the plain function, because go() is not rewritten.
                    out = out (after ~ /^[ \t]*(as[ \t]|::)/ ? name : name "_at")
                } else if (after ~ /^[ \t]*\(/ && out !~ /fn[ \t]+$/) {
                    sub(/^[ \t]*\(/, "", text)
                    out = out name "_at(" FNR (text ~ /^[ \t]*\)/ ? "" : ", ")
                } else {
                    out = out name
                }
            }
            return out text rest
        }

        BEGIN { count = split(names, list, " ") }

        # The first pass finds the functions the file defines itself, which stay as they are.
        NR == FNR {
            for (i = 1; i <= count; i++) {
                if ($0 ~ "(^|[^A-Za-z0-9_])fn[ \t]+" list[i] "[ \t]*[(<]") own[list[i]] = 1
            }
            next
        }

        {
            if ($0 ~ /^[ \t]*(pub[ \t]+)?use[ \t]/) importing = 1
            line = $0
            for (i = 1; i <= count; i++) {
                if (!(list[i] in own)) line = rewrite(line, list[i], importing)
            }
            print line
            if (importing && $0 ~ /;/) importing = 0
        }
    ' "${file}" "${file}" > "${file}.rewritten" || exit 1
    mv "${file}.rewritten" "${file}"
done
