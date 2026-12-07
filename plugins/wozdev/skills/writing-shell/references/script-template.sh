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

process_file() {
    local file="$1"
    # Parameter expansion, not basename: a name like -input.txt is not parsed as an option.
    local name="${file##*/}"
    local dest="$output_dir/$name"
    # Never overwrite: an existing file, or an earlier input with the same name, is an error.
    [[ ! -e "$dest" ]] || die "refusing to overwrite existing file: $dest"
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

    local file
    for file in "${files[@]}"; do
        [[ -f "$file" ]] || die "not a file: $file"
        process_file "$file"
    done
}

main "$@"
