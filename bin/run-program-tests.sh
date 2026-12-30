#!/usr/bin/env sh

# Synopsis:
# Test bin/build-program.sh and bin/run-program.sh by building the programs in
# program-tests/ and running them with a stand-in for the caller on the other
# end of the two named pipes.

# Output:
# Outputs what differs from the expected calls, output and exit codes.

# Example:
# ./bin/run-program-tests.sh

exit_code=0
work_dir=$(mktemp -d)

# Copies a program's folder to a place the build can write to, and builds it.
# $1: program folder
# $2: a folder to take the library's files from as well (optional)
build_program() {
    rm -rf "${work_dir}/program"
    mkdir "${work_dir}/program"
    if [ -n "$2" ]; then
        cp "$2/interop.cairo" "$2/maze.cairo" "$2/preprocess.sh" "${work_dir}/program/"
    fi
    cp -r "$1/." "${work_dir}/program"
    : > "${work_dir}/build-events"
    INTEROP_CALLS="${work_dir}/build-events" bin/build-program.sh "${work_dir}/program" > "${work_dir}/build-output" 2>&1
    build_exit_code=$?
}

# Runs the built program, records each line it sends, and answers each one with the given reply.
# $1: reply to each call
run_program() {
    rm -f "${work_dir}/calls" "${work_dir}/replies"
    mkfifo "${work_dir}/calls" "${work_dir}/replies"
    : > "${work_dir}/received"

    # The program opens the pipes again for each call, so the stand-in keeps both ends of each open.
    (
        exec 3<> "${work_dir}/calls" 4<> "${work_dir}/replies"
        while IFS= read -r call <&3; do
            printf "%s\n" "${call}" >> "${work_dir}/received"
            case "${call}" in @*) continue ;; esac
            printf '%b\n' "$1" >&4
        done
    ) &
    caller=$!

    INTEROP_CALLS="${work_dir}/calls" INTEROP_REPLIES="${work_dir}/replies" \
        bin/run-program.sh "${work_dir}/program" > "${work_dir}/output" 2>&1
    program_exit_code=$?

    kill "${caller}" 2> /dev/null
    wait "${caller}" 2> /dev/null
}

check() {
    if [ "$2" != "$3" ]; then
        echo "$1: expected '$3', got '$2'"
        exit_code=1
    fi
}

received() {
    tr '\n\t' ', ' < "${work_dir}/received"
}

echo "maze: one build, then three runs of it"
build_program program-tests/maze
check "maze: build exit code" "${build_exit_code}" 0
check "maze: build output" "$(cat "${work_dir}/build-output")" ""

echo "maze: comparing the calls to expected_calls.txt"
run_program 'ok\ttrue'
diff "${work_dir}/received" program-tests/maze/expected_calls.txt || exit_code=1
check "maze: exit code" "${program_exit_code}" 0
check "maze: output" "$(cat "${work_dir}/output")" "Finished"

echo "maze: a failed call stops the program"
run_program 'error\tYou walked into a wall'
check "maze, failed call: calls" "$(received)" "@launched programs.stdout programs.executed_lines programs.stdout_per_line programs.structured_errors,@line_started 5,move 5,"
check "maze, failed call: exit code" "${program_exit_code}" 1
check "maze, failed call: output" "$(cat "${work_dir}/output")" ""

echo "maze: a done reply ends the program"
run_program 'done'
check "maze, done: calls" "$(received)" "@launched programs.stdout programs.executed_lines programs.stdout_per_line programs.structured_errors,@line_started 5,move 5,"
check "maze, done: exit code" "${program_exit_code}" 0
check "maze, done: output" "$(cat "${work_dir}/output")" ""

echo "lines: a traced build, with one value it can't report after it was moved"
build_program program-tests/lines program-tests/maze
check "lines: build exit code" "${build_exit_code}" 0
check "lines: build output" "$(cat "${work_dir}/build-output")" ""
run_program 'ok\ttrue'
diff "${work_dir}/received" program-tests/lines/expected_calls.txt || exit_code=1
check "lines: exit code" "${program_exit_code}" 0
check "lines: output" "$(cat "${work_dir}/output")" "Walked 2"

echo "endless: a loop that never ends builds traced, with no warning"
build_program program-tests/endless program-tests/maze
check "endless: build exit code" "${build_exit_code}" 0
check "endless: build output" "$(cat "${work_dir}/build-output")" ""
check "endless: traced" "$(test -f "${work_dir}/program/program/.worlds-traced" && echo yes)" "yes"
run_program 'done'
check "endless: calls" "$(received)" "@launched programs.stdout programs.executed_lines programs.stdout_per_line programs.structured_errors,@line_started 5,@line_started 6,move 6,"
check "endless: exit code" "${program_exit_code}" 0

echo "unreachable: the student's own warning names their line"
build_program program-tests/unreachable program-tests/maze
check "unreachable: build exit code" "${build_exit_code}" 0
grep -q -e "--> main.cairo:8:" "${work_dir}/build-output" || {
    echo "unreachable: the build's output has no warning for line 8"
    cat "${work_dir}/build-output"
    exit_code=1
}
check "unreachable: traced" "$(test -f "${work_dir}/program/program/.worlds-traced" && echo yes)" "yes"

echo "panics: a panic gives exit code 1 and Scarb's line"
build_program program-tests/panics
check "panics: build exit code" "${build_exit_code}" 0
run_program 'ok'
check "panics: exit code" "${program_exit_code}" 1
check "panics: output" "$(cat "${work_dir}/output")" "Started
error: Panicked with \"Something went wrong\"."
check "panics: calls" "$(received)" "@launched programs.stdout programs.executed_lines programs.stdout_per_line programs.structured_errors,@line_started 3,@stdout_written 3 Started\\n,@line_started 4,@error_raised runtime 4 panic Something went wrong,@error_frame_added 4 main.cairo main,"

echo "does-not-compile: the compiler's error and exit code come back from the build"
build_program program-tests/does-not-compile
check "does-not-compile: build exit code" "${build_exit_code}" 1
grep -q -e "--> main.cairo:3:" "${work_dir}/build-output" || {
    echo "does-not-compile: the build's output has no compile error for line 3"
    cat "${work_dir}/build-output"
    exit_code=1
}

check "does-not-compile: build events" "$(grep '^@error_raised' "${work_dir}/build-events" | cut -f 1-11)" "$(printf '@error_raised\tcompile\t3\t\tMismatched types. The type `core::integer::u32` cannot be created from a string literal.\tfile\tmain.cairo\tstart_column\t22\tend_line\t3')"
check "does-not-compile: end column" "$(grep '^@error_raised' "${work_dir}/build-events" | cut -f 12-13)" "$(printf 'end_column\t28')"

echo "syntax-error: the first syntax error is sent, and the errors after it aren't"
build_program program-tests/syntax-error
check "syntax-error: build exit code" "${build_exit_code}" 1
check "syntax-error: build events" "$(grep '^@error_raised' "${work_dir}/build-events" | cut -f 1-13)" "$(printf "@error_raised\tsyntax\t3\t\tMissing token ';'.\tfile\tmain.cairo\tstart_column\t19\tend_line\t3\tend_column\t19")"

echo "does-not-compile: a program that wasn't built doesn't run"
run_program 'ok'
check "does-not-compile: exit code" "${program_exit_code}" 1
grep -q "Build it with bin/build-program.sh first" "${work_dir}/output" || {
    echo "does-not-compile: the output doesn't say that the program wasn't built"
    exit_code=1
}

rm -r "${work_dir}"
exit ${exit_code}
