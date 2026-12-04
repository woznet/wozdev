#!/usr/bin/env bash
# Sort plugins[] in .claude-plugin/marketplace.json by name, case-insensitive:
# the order invariant I1 of the validate-plugins CI action requires.
#
# Usage:
#   sort-marketplace.sh            sort the file in place
#   sort-marketplace.sh --check    exit 1 if the file is not sorted
#   sort-marketplace.sh --staged   pre-commit mode: if the staged file is
#                                  unsorted, sort it and stage the result
#                                  (refuses when the file has unstaged edits)
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
file="$root/.claude-plugin/marketplace.json"
mode="${1:-fix}"

command -v jq >/dev/null || { echo 'sort-marketplace: jq is required' >&2; exit 2; }

sort_filter='.plugins |= sort_by(.name | ascii_downcase)'
is_sorted='[.plugins[].name | ascii_downcase] | . == sort'

case "$mode" in
  fix)
    tmp="$(mktemp)"
    jq "$sort_filter" "$file" > "$tmp"
    mv "$tmp" "$file"
    ;;
  --check)
    if [ "$(jq "$is_sorted" "$file")" != 'true' ]; then
      echo 'marketplace.json: plugins[] is not sorted by name; run .github/scripts/sort-marketplace.sh' >&2
      exit 1
    fi
    ;;
  --staged)
    rel='.claude-plugin/marketplace.json'
    git diff --cached --quiet -- "$rel" && exit 0
    [ "$(git show ":$rel" | jq "$is_sorted")" = 'true' ] && exit 0
    if ! git diff --quiet -- "$rel"; then
      echo "$rel: plugins[] is not sorted, and the file has unstaged edits." >&2
      echo 'Stage or stash them, or run .github/scripts/sort-marketplace.sh, then commit again.' >&2
      exit 1
    fi
    "$0"
    git add -- "$rel"
    echo "$rel: sorted plugins[] by name and staged the result."
    ;;
  *)
    echo "usage: $0 [--check | --staged]" >&2
    exit 2
    ;;
esac
