#!/usr/bin/env bash
# tool.sh - print a greeting for each name given.
#
# Usage: tool.sh NAME...
set -euo pipefail

readonly SCRIPT_NAME="${0##*/}"

die() {
	printf '%s: error: %s\n' "$SCRIPT_NAME" "$1" >&2
	exit "${2:-1}"
}

greet() {
	local name="$1"
	printf 'hello, %s\n' "$name"
}

main() {
	if [[ $# -eq 0 ]]; then
		die "usage: $SCRIPT_NAME NAME..." 2
	fi
	local name
	for name in "$@"; do
		greet "$name"
	done
}

main "$@"
