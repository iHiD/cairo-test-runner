#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, with main.cairo as its entry file

# Output:
# The compiler's errors and warnings on the error output, and its exit code.
# The built program is left in the folder, as a Scarb package named "program".
# If a traced copy of main.cairo also compiles, that copy is the program, and it sends each line it runs.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\tprograms.stdout\tprograms.executed_lines\tprograms.stdout_per_line\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(cd "$(dirname "$0")/.." && pwd)
program_dir=$(realpath "${1%/}") || exit 1
project_dir="${program_dir}/program"
check_dir="${program_dir}/program-check"

# The folder holds Cairo modules with no package around them, so the package
# is made here, with a copy of them as its code and each file as a module.
# $1: the package's folder
make_package() {
    rm -rf "$1"
    mkdir -p "$1/src" || exit 1
    for file in "${program_dir}"/*.cairo; do
        if [ -f "${file}" ]; then
            cp "${file}" "$1/src/"
            echo "mod $(basename "${file}" .cairo);" >> "$1/src/lib.cairo"
        fi
    done

    cat > "$1/Scarb.toml" <<TOML
[package]
name = "program"
version = "0.1.0"
edition = "2024_07"
experimental-features = ["negative_impls"]

[[target.executable]]

[cairo]
enable-gas = false

# The interop layer sends each call through the program's output, and bin/run-program.sh passes it on.
[features]
default = ["calls_on_stdout"]
calls_on_stdout = []

[dependencies]
cairo_execute = "*"
TOML
}

# Builds a package, and keeps the compiler's output with the names of the files
# as they are in the program's folder.
# The container has no network access and a read-only root, so Scarb keeps its cache in the folder.
# $1: the package's folder
build() {
    output=$(cd "$1" && scarb --offline --global-cache-dir "${project_dir}/.cache" build 2>&1)
    exit_code=$?
    output=$(printf '%s\n' "${output}" | sed -e '/^ *Compiling /d' -e '/^ *Finished /d' -e "s|$1/src/||")
}

print_output() {
    if [ -n "${output}" ]; then
        printf '%s\n' "${output}" >&2
    fi
}

# Writes the traced copy of main.cairo over the package's main.cairo, from the copy kept in main.plain.
# The copy keeps every line where it was, so the compiler names the same lines.
# $1: the lines to leave without calls that report values, separated by commas
trace() {
    if "${runner_dir}/bin/worlds_lines" --skip-lines "$1" "${project_dir}/main.plain" > "${project_dir}/main.traced"; then
        mv "${project_dir}/main.traced" "${project_dir}/src/main.cairo"
    else
        rm "${project_dir}/main.traced"
        return 1
    fi
}

make_package "${project_dir}"

# Cairo gives a function no way to learn the line it was called from.
# A library that needs the line can put preprocess.sh in the folder.
# It gets the path of the copy of the code and changes the copy.
if [ -f "${program_dir}/preprocess.sh" ]; then
    sh "${program_dir}/preprocess.sh" "${project_dir}/src" >&2 || exit 1
fi

traced=0
if [ -f "${project_dir}/src/main.cairo" ]; then
    cp "${project_dir}/src/main.cairo" "${project_dir}/main.plain"
    cp "${runner_dir}/line-trace/worlds_trace.cairo" "${project_dir}/src/"
    echo "mod worlds_trace;" >> "${project_dir}/src/lib.cairo"
    # A file that doesn't parse is built as it is, so the compiler reports its errors.
    trace "" 2> /dev/null && traced=1
fi

# The run reads .worlds-traced to know whether the program sends its lines.
build "${project_dir}"
if [ ${exit_code} -eq 0 ] && [ -z "${output}" ]; then
    [ ${traced} -eq 1 ] && touch "${project_dir}/.worlds-traced"
    exit 0
fi

if [ ${traced} -eq 0 ] && [ ! -f "${program_dir}/preprocess.sh" ]; then
    print_output
    exit ${exit_code}
fi

# The compiler had something to say about the changed copy. The code as it was
# written is built as well, so the errors and warnings show the student's own text.
changed_output="${output}"
changed_exit_code=${exit_code}
make_package "${check_dir}"
# The first build's cache of the core library makes this build shorter.
cp -r "${project_dir}/target" "${check_dir}/target"
build "${check_dir}"
rm -rf "${check_dir}"
print_output
if [ ${exit_code} -ne 0 ]; then
    exit ${exit_code}
fi

if [ ${traced} -eq 1 ]; then
    if [ ${changed_exit_code} -eq 0 ]; then
        touch "${project_dir}/.worlds-traced"
        exit 0
    fi

    # The traced copy failed where the code as written compiles, for example because a
    # traced value had been moved. The lines that failed are traced again without the
    # calls that report values, once.
    skip=$(printf '%s\n' "${changed_output}" | sed -n 's/^ *--> main\.cairo:\([0-9]*\):.*/\1/p' | sort -un | paste -sd, -)
    if [ -n "${skip}" ] && trace "${skip}"; then
        build "${project_dir}"
        if [ ${exit_code} -eq 0 ]; then
            touch "${project_dir}/.worlds-traced"
            exit 0
        fi
    fi

    # The program is the code with no tracing.
    cp "${project_dir}/main.plain" "${project_dir}/src/main.cairo"
    build "${project_dir}"
    changed_output="${output}"
    changed_exit_code=${exit_code}
fi

if [ ${changed_exit_code} -ne 0 ]; then
    output="${changed_output}"
    print_output
fi
exit ${changed_exit_code}
