#!/usr/bin/env bash
# Fail when a wozdev skill would not load or work in GitHub Copilot in VS Code,
# which reads the same SKILL.md files as Claude Code. For each
# plugins/wozdev/skills/<folder>/SKILL.md:
#   - name equals the folder, at most 64 lowercase letters, digits, or hyphens
#   - description is one line of at most 1024 characters
#   - no ${CLAUDE_...} variable, which Copilot does not expand in skill text
#
# Usage:
#   check-skill-portability.sh            check the working tree (CI)
#   check-skill-portability.sh --staged   check the staged files (pre-commit)
set -euo pipefail

max_name=64
max_description=1024
mode="${1:-}"
root="$(git rev-parse --show-toplevel)"
cd "$root"

command -v jq >/dev/null || {
  echo 'check-skill-portability: jq is required' >&2
  exit 2
}

# Print a file's contents from the index (--staged) or the working tree.
read_file() {
  if [ "$mode" = '--staged' ]; then
    git show ":$1"
  else
    cat "$1"
  fi
}

# Print one frontmatter value from SKILL.md text on stdin, decoded: quotes
# removed and escapes resolved, so its length is the one an agent sees. JSON
# strings cover the double-quoted YAML escapes in use; fails on any other.
field() {
  awk -v key="$1:" '
    { sub(/\r$/, "") }
    /^---$/ { if (++fences == 2) exit; next }
    fences == 1 && index($0, key) == 1 {
      value = substr($0, length(key) + 1)
      gsub(/^[ \t]+|[ \t]+$/, "", value)
      print value
      exit
    }' | jq -Rr '
    if startswith("\"") then fromjson
    elif startswith("\u0027") then .[1:-1] | gsub("\u0027\u0027"; "\u0027")
    else . end'
}

status=0
fail() {
  echo "::error file=$1::$2"
  echo "check-skill-portability: $1: $2" >&2
  status=1
}

if [ "$mode" = '--staged' ]; then
  skills=$(git ls-files --cached -- 'plugins/wozdev/skills/*/SKILL.md')
else
  skills=$(ls plugins/wozdev/skills/*/SKILL.md)
fi

for skill in $skills; do
  content=$(read_file "$skill")
  folder=$(basename "$(dirname "$skill")")
  if ! name=$(field name <<<"$content") || ! description=$(field description <<<"$content"); then
    fail "$skill" 'name or description has quoting this check cannot read; use single quotes.'
    continue
  fi

  if [ "$name" != "$folder" ]; then
    fail "$skill" "name '$name' does not match its folder '$folder'."
  fi
  if ! [[ "$name" =~ ^[a-z0-9-]+$ ]] || [ "${#name}" -gt "$max_name" ]; then
    fail "$skill" "name '$name' must be at most $max_name lowercase letters, digits, or hyphens."
  fi

  # jq counts characters whatever the locale; bash and awk may count bytes.
  length=$(jq -Rs 'rtrimstr("\n") | length' <<<"$description")
  case "$description" in
    '' | '|'* | '>'*) fail "$skill" 'description must be present and on one line.' ;;
  esac
  if [ "$length" -gt "$max_description" ]; then
    fail "$skill" "description is $length characters; the limit is $max_description."
  fi

  # shellcheck disable=SC2016  # the literal text is what we look for
  if grep -qF '${CLAUDE_' <<<"$content"; then
    fail "$skill" 'uses a ${CLAUDE_...} variable; write <skill-dir> instead.'
  fi
done

if [ "$status" -eq 0 ]; then
  echo 'check-skill-portability: every wozdev skill can load in VS Code.'
fi
exit "$status"
