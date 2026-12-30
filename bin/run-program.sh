#!/usr/bin/env sh

# Synopsis:
# Run the program in a folder once, after bin/build-program.sh has built it.

# Arguments:
# $1: path to the folder that holds the built program

# Environment:
# INTEROP_CALLS and INTEROP_REPLIES are the paths of two named pipes, set by the caller.
# The program reads each reply from INTEROP_REPLIES, and this script writes its calls and events to INTEROP_CALLS.

# Output:
# The program's output, error output and exit code.
# A program that panics ends with exit code 1, after Scarb's line that names the panic.
# A program that panics with the text "exit <code>" ends with that code, and the line is left out.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/run-program.sh path/to/program/folder/" >&2
    exit 1
fi

cd "$1" || exit 1

if [ ! -f program/target/dev/program.executable.json ]; then
    echo "The program has not been built. Build it with bin/build-program.sh first." >&2
    exit 1
fi

cd program || exit 1

features="programs.stdout"
if [ -f .worlds-traced ]; then
    features="${features}	programs.executed_lines	programs.stdout_per_line"
fi
features="${features}	programs.structured_errors"
# The script keeps this end of the calls pipe open until the program ends, so a
# caller that reads the pipe until it closes also reads every call and event.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    printf '@launched\t%s\n' "${features}" >&9
fi

# Scarb prints "Executing program" before the program's output, and a panic as the last line.
# Cairo has no exit function, so a panic is the only way a program can stop early.
#
# Cairo has no state that outlives a function, and a program can only reach the pipes
# through Scarb's shell oracle. So the program prints each world call and each event of
# the traced copy as a line that starts with #worlds#, and awk passes them to the
# calls pipe in the order they were printed. awk keeps the tracer's state: the current
# line of each frame, the variables' last values and the limit on lines.
{
    scarb --offline --global-cache-dir .cache execute --no-build --output none
    echo $? > target/exit-code
} | awk -v limit=10000 '
    BEGIN {
        mark = "#worlds#"
        calls = ENVIRON["INTEROP_CALLS"]
        short_string = "\\(\047[^\047]*\047\\)"
    }

    function send(text) {
        if (calls != "") printf "%s\n", text > calls
    }

    # Each event is a letter, then its fields separated by tabs.
    # C name line args: a world call. E function name line: a function starts. R function: it returns.
    # L line function: a line starts. V line name value: a variable changed.
    # M line name value: a variable may have changed, and is sent if its value differs.
    # P line text: the program printed this text. It is sent, and printed as well.
    function event(text,    field, value, key) {
        split(text, field, "\t")
        if (field[1] == "C") {
            send(substr(text, 3))
            current[depth] = field[3]
            if (calls != "") fflush(calls)
        } else if (field[1] == "E") {
            depth++
            function_id[depth] = field[2]
            function_name[depth] = field[3]
            current[depth] = ""
            frame[depth] = ++frames
        } else if (field[1] == "R") {
            if (depth > 0 && function_id[depth] == field[2]) depth--
        } else if (field[1] == "L") {
            # A function that returns through `?` sends no R, so its frame is left here.
            while (depth > 1 && function_id[depth] != field[3]) depth--
            # Statements on one line send the line once, unless a world call comes between them.
            if (current[depth] == field[2]) return
            current[depth] = field[2]
            if (stopped) return
            if (++lines > limit) {
                stopped = 1
                send("@lines_stopped\t" field[2])
            } else {
                send("@line_started\t" field[2])
            }
        } else if (field[1] == "P") {
            value = text
            sub(/^[^\t]*\t[^\t]*\t/, "", value)
            send("@stdout_written\t" field[2] "\t" value)
            printf "%s", unescape(value)
            fflush()
        } else if (field[1] == "V" || field[1] == "M") {
            if (stopped) return
            value = text
            sub(/^[^\t]*\t[^\t]*\t[^\t]*\t/, "", value)
            key = frame[depth] SUBSEP field[3]
            if (field[1] == "M" && (key in last) && last[key] == value) return
            last[key] = value
            send("@variable_changed\t" field[2] "\t" field[3] "\t" value)
        }
    }

    function escape(text,    escaped, i, char) {
        escaped = ""
        for (i = 1; i <= length(text); i++) {
            char = substr(text, i, 1)
            if (char == "\\") escaped = escaped "\\\\"
            else if (char == "\t") escaped = escaped "\\t"
            else if (char == "\r") escaped = escaped "\\r"
            else escaped = escaped char
        }
        return escaped
    }

    # Scarb prints a panic as `Panicked with "<text>".` for a ByteArray, and as
    # `Panicked with 0x... (<the text in quotes>).` for each short string. A panic carries no line,
    # so the error takes the current line of each frame from the tracer.
    function panicked(text,    message, found, frame_depth) {
        message = text
        sub(/^.*error: Panicked with /, "", message)
        if (message ~ /^".*"\.$/) {
            message = substr(message, 2, length(message) - 3)
        } else if (match(message, short_string)) {
            found = ""
            while (match(message, short_string)) {
                found = found (found == "" ? "" : ", ") substr(message, RSTART + 2, RLENGTH - 4)
                message = substr(message, RSTART + RLENGTH)
            }
            message = found
        } else {
            sub(/\.$/, "", message)
        }
        send("@error_raised\truntime\t" current[depth] "\tpanic\t" escape(message))
        for (frame_depth = depth; frame_depth >= 1; frame_depth--) {
            send("@error_frame_added\t" current[frame_depth] "\tmain.cairo\t" function_name[frame_depth])
        }
        if (calls != "") fflush(calls)
    }

    function unescape(text,    plain, i, char) {
        plain = ""
        for (i = 1; i <= length(text); i++) {
            char = substr(text, i, 1)
            if (char == "\\" && i < length(text)) {
                char = substr(text, ++i, 1)
                if (char == "t") char = "\t"
                else if (char == "n") char = "\n"
                else if (char == "r") char = "\r"
            }
            plain = plain char
        }
        return plain
    }

    NR == 1 && /^ *Executing program$/ { next }
    held { print line; held = 0 }
    substr($0, 1, 8) == mark { event(substr($0, 9)); next }
    /error: Panicked with "exit [0-9]+"\.$/ { line = $0; held = 1; next }
    /error: Panicked with / { panicked($0) }
    { print; fflush() }
    END {
        if (calls != "") fflush(calls)
        if (held) {
            code = line
            sub(/^.*error: Panicked with "exit /, "", code)
            sub(/error: Panicked with "exit [0-9]+"\.$/, "", line)
            printf "%s", line
            exit code + 0
        }
        getline code < "target/exit-code"
        exit code + 0
    }
'
