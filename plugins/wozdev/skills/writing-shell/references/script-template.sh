#!/usr/bin/env bash
# script-name - one line on what this script does.
#
# Usage: script-name [-n|--dry-run] [-v|--verbose] [-o|--output DIR] FILE...
set -euo pipefail

readonly SCRIPT_NAME="${0##*/}"

dry_run=0
verbose=0
output_dir='.'
work_dir=''

usage() {
    cat <<EOF
Usage: $SCRIPT_NAME [options] FILE...

One or two sentences on what the script does.

Options:
  -n, --dry-run       Print what would be done without changing anything
  -v, --verbose       Print progress to stderr
  -o, --output DIR    Write results to DIR (default: .)
  -h, --help          Show this help and exit
EOF
}

# die MESSAGE [EXIT_CODE] - print an error to stderr and exit.
die() {
    printf '%s: error: %s\n' "$SCRIPT_NAME" "$1" >&2
    exit "${2:-1}"
}

log() {
    if [[ "$verbose" -eq 1 ]]; then
        printf '%s: %s\n' "$SCRIPT_NAME" "$*" >&2
    fi
}

# run CMD [ARG...] - run a command, or only print it in dry-run mode.
run() {
    if [[ "$dry_run" -eq 1 ]]; then
        printf 'dry-run:' >&2
        printf ' %q' "$@" >&2
        printf '\n' >&2
        return 0
    fi
    "$@"
}

cleanup() {
    if [[ -n "$work_dir" ]]; then
        rm -rf "$work_dir"
    fi
}

require() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "'$tool' is required but not installed"
    done
}

# preflight FILE... - validate every input and destination before anything is changed,
# so --dry-run reports the same errors a real run would hit.
preflight() {
    local file name seen
    local -a names=()
    for file in "$@"; do
        [[ -f "$file" ]] || die "not a file: $file"
        # Parameter expansion, not basename: a name like -input.txt is not parsed as an option.
        name="${file##*/}"
        for seen in ${names[@]+"${names[@]}"}; do
            [[ "$seen" != "$name" ]] || die "two inputs share the name: $name"
        done
        names+=("$name")
        [[ ! -e "$output_dir/$name" ]] || die "refusing to overwrite existing file: $output_dir/$name"
    done
}

process_file() {
    local file="$1"
    local dest="$output_dir/${file##*/}"
    log "processing $file"
    run cp -- "$file" "$dest"
}

main() {
    local -a files=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -n | --dry-run) dry_run=1 ;;
            -v | --verbose) verbose=1 ;;
            -o | --output)
                [[ $# -ge 2 ]] || die "$1 needs a value"
                output_dir="$2"
                shift
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            --)
                shift
                files+=("$@")
                break
                ;;
            -*) die "unknown option: $1 (see --help)" 2 ;;
            *) files+=("$1") ;;
        esac
        shift
    done

    [[ ${#files[@]} -gt 0 ]] || {
        usage >&2
        exit 2
    }
    require cp
    [[ -d "$output_dir" ]] || die "output directory not found: $output_dir"

    work_dir="$(mktemp -d)"
    trap cleanup EXIT

    preflight "${files[@]}"

    local file
    for file in "${files[@]}"; do
        process_file "$file"
    done
}

main "$@"
