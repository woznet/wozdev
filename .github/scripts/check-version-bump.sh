#!/usr/bin/env bash
# Fail when a plugin's components changed but its plugin.json version was not strictly increased.
# Components are plugins/<name>/{skills,agents,commands,hooks}/; the manifest is
# plugins/<name>/.claude-plugin/plugin.json. A plugin with no manifest at the base is new and skipped.
#   check-version-bump.sh <base-ref>         compare <base-ref> to HEAD (CI)
#   check-version-bump.sh --fix <base-ref>   as above, but bump each unbumped version in the working
#                                            tree instead of failing: the last number of the higher of
#                                            the base and HEAD versions goes up by one. Prints one
#                                            "<plugin> <old> <new>" line per bump on stdout.
#   check-version-bump.sh --staged           compare HEAD to the index (pre-commit)
set -euo pipefail

usage() {
  echo "usage: $0 <base-ref> | --fix <base-ref> | --staged" >&2
  exit 2
}

fix=0
if [ "${1-}" = '--fix' ]; then
  fix=1
  shift
fi
if [ $# -ne 1 ] || { [ "$fix" -eq 1 ] && [ "$1" = '--staged' ]; }; then
  usage
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "check-version-bump: jq is required but not installed (https://jqlang.org/download/)." >&2
  exit 1
fi

diff_opts=(-c core.quotepath=false diff --name-only --no-renames)

if [ "$1" = '--staged' ]; then
  changed=$(git "${diff_opts[@]}" --cached)
  old_rev='HEAD'
  new_rev=''
else
  # Three dots: only what HEAD changed since it left <base-ref>, so a branch behind its base
  # is not blamed for the base's own later changes.
  changed=$(git "${diff_opts[@]}" "$1...HEAD")
  old_rev="$1"
  new_rev='HEAD'
fi

plugins=$(sed -nE 's#^plugins/([^/]+)/(skills|agents|commands|hooks)/.*#\1#p' <<<"$changed" | sort -u)

numeric='^[0-9]+(\.[0-9]+)*$'
status=0

for plugin in $plugins; do
  manifest="plugins/$plugin/.claude-plugin/plugin.json"

  if ! git cat-file -e "$old_rev:$manifest" 2>/dev/null; then
    continue
  fi

  if ! git cat-file -e "$new_rev:$manifest" 2>/dev/null; then
    echo "check-version-bump: $plugin: $manifest is missing." >&2
    status=1
    continue
  fi

  old=$(git show "$old_rev:$manifest" | jq -r '.version')
  new=$(git show "$new_rev:$manifest" | jq -r '.version')

  if ! grep -Eq "$numeric" <<<"$new"; then
    echo "check-version-bump: $plugin: version '$new' in $manifest is missing or not numeric (expected e.g. 1.2.3)." >&2
    status=1
    continue
  fi

  highest=$(printf '%s\n%s\n' "$old" "$new" | sort -V | tail -n 1)

  if [ "$new" != "$old" ] && [ "$highest" = "$new" ]; then
    continue
  fi

  if [ "$fix" -eq 0 ]; then
    echo "check-version-bump: $plugin: components changed but version not bumped ($old -> $new) in $manifest." >&2
    status=1
    continue
  fi

  if ! grep -Eq "$numeric" <<<"$highest"; then
    echo "check-version-bump: $plugin: base version '$old' in $manifest is not numeric; cannot bump it." >&2
    status=1
    continue
  fi

  bumped=$(awk -F. -v OFS=. '{ $NF = $NF + 1; print }' <<<"$highest")
  # Rewrite only the first "version" value, so the rest of the file keeps its formatting.
  sed -i -E '0,/"version"[[:space:]]*:[[:space:]]*"[^"]*"/s//"version": "'"$bumped"'"/' "$manifest"

  if [ "$(jq -r '.version' "$manifest")" != "$bumped" ]; then
    echo "check-version-bump: $plugin: could not write version $bumped to $manifest." >&2
    status=1
    continue
  fi

  echo "$plugin $new $bumped"
done

exit "$status"
