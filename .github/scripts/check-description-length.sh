#!/usr/bin/env bash
# Fail when a plugin description is longer than 500 characters, the limit
# Claude enforces when it syncs the marketplace ("Plugin description must be
# at most 500 characters."). Checks every plugins[].description in
# .claude-plugin/marketplace.json and the description in each
# plugins/<name>/.claude-plugin/plugin.json.
#
# Usage:
#   check-description-length.sh            check the working tree (CI)
#   check-description-length.sh --staged   check the staged files (pre-commit)
set -euo pipefail

max=500
mode="${1:-}"
root="$(git rev-parse --show-toplevel)"
cd "$root"

command -v jq >/dev/null || { echo 'check-description-length: jq is required' >&2; exit 2; }

# Print a file's contents from the index (--staged) or the working tree.
# Prints nothing when the file does not exist there.
read_file() {
  if [ "$mode" = '--staged' ]; then
    git show ":$1" 2>/dev/null || true
  elif [ -f "$1" ]; then
    cat "$1"
  fi
}

if [ "$mode" = '--staged' ]; then
  manifests=$(git ls-files --cached -- 'plugins/*/.claude-plugin/plugin.json')
else
  manifests=$(ls plugins/*/.claude-plugin/plugin.json 2>/dev/null || true)
fi

status=0

# Read "<label><TAB><length>" lines and report the ones over the limit.
report() {
  local file="$1" label len
  while IFS=$'\t' read -r label len; do
    [ -n "$label" ] || continue
    if [ "$len" -gt "$max" ]; then
      echo "::error file=$file::$label description is $len characters; the limit is $max."
      echo "check-description-length: $file: $label description is $len characters (max $max)." >&2
      status=1
    fi
  done
}

marketplace='.claude-plugin/marketplace.json'
content=$(read_file "$marketplace")
if [ -n "$content" ]; then
  report "$marketplace" < <(jq -r '.plugins[]? | select(.description) | "\(.name)\t\(.description | length)"' <<<"$content")
fi

for manifest in $manifests; do
  content=$(read_file "$manifest")
  [ -n "$content" ] || continue
  report "$manifest" < <(jq -r 'select(.description) | "\(.name // "plugin")\t\(.description | length)"' <<<"$content")
done

if [ "$status" -eq 0 ]; then
  echo "check-description-length: every plugin description is at most $max characters."
fi
exit "$status"
