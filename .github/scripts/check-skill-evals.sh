#!/usr/bin/env bash
# check-skill-evals.sh - validate skill eval files and keep evals and skill text in separate changes.
#
# Usage: check-skill-evals.sh [BASE_REF]
#
# 1. Every plugins/*/skills/*/evals/ folder is checked: evals.json, trigger-evals.json, and
#    noise-floor.json must parse and have the fields scripts/skill-eval/Invoke-SkillEval.ps1 reads.
# 2. With BASE_REF, the change from BASE_REF to HEAD must not touch a skill's evals/ and its SKILL.md or
#    references/ together. A grader and the text it grades change in separate PRs, so a skill can never
#    pass by weakening its own evals.
set -euo pipefail

readonly SCRIPT_NAME="${0##*/}"

status=0

fail() {
    printf '%s: %s\n' "$SCRIPT_NAME" "$1" >&2
    status=1
}

# check_json FILE JQ_FILTER MESSAGE - fail with MESSAGE unless the filter is true for FILE.
check_json() {
    local file="$1" filter="$2" message="$3"
    if ! jq -e "$filter" "$file" >/dev/null 2>&1; then
        fail "$file: $message"
    fi
}

check_evals_dir() {
    local dir="$1" skill file
    skill="$(basename "$(dirname "$dir")")"

    file="$dir/evals.json"
    if [[ -f "$file" ]]; then
        if ! jq -e . "$file" >/dev/null 2>&1; then
            fail "$file: not valid JSON"
        else
            check_json "$file" ".skill_name == \"$skill\"" "skill_name must be \"$skill\""
            check_json "$file" '(.grader | type) == "string"' 'grader must name a script in evals/'
            check_json "$file" '(.evals | type) == "array" and (.evals | length) > 0' 'evals must be a non-empty array'
            check_json "$file" '[.evals[].id] | length == (unique | length)' 'eval ids must be unique'
            check_json "$file" 'all(.evals[]; (.id | type) == "string" and (.prompt | type) == "string" and (.output | type) == "string")' 'every eval needs string id, prompt, and output'
            check_json "$file" 'all(.evals[]; .split == "train" or .split == "test")' 'every eval split must be train or test'
            check_json "$file" 'any(.evals[]; .split == "test")' 'at least one eval must be in the held-out test split'
            check_json "$file" 'all(.evals[]; (.base // "script") == "script" or .base == "none")' 'base must be script or none'
            check_json "$file" 'all(.evals[]; (.assertions | type) == "array")' 'every eval needs an assertions array'
            check_json "$file" 'all(.evals[]; .base != "none" or (.assertions | length) > 0)' 'an eval with base none needs at least one assertion'
            check_json "$file" 'all(.evals[].assertions[]; (.description | type) == "string")' 'every assertion needs a description'
            check_json "$file" 'all(.evals[].assertions[]; .type == "regex" or .type == "not_regex" or .type == "unchanged" or .type == "behavior")' 'assertion type must be regex, not_regex, unchanged, or behavior'
            check_json "$file" 'all(.evals[].assertions[] | select(.type == "regex" or .type == "not_regex"); (.pattern | type) == "string")' 'regex assertions need a pattern'
            check_json "$file" 'all(.evals[]; (.files | type) == "array" and all(.files[]; type == "string"))' 'every eval needs a files array of paths ([] for no inputs)'
            check_json "$file" 'all(.evals[].assertions[] | select(.type == "unchanged"); (.path | type) == "string" and (.fixture | type) == "string")' 'unchanged assertions need a path and a fixture'
            check_json "$file" 'all(.evals[].assertions[] | select(.type == "behavior"); (.expect_exit == null) or (.expect_exit | type) == "number" or (.expect_exit | type) == "array" or .expect_exit == "nonzero")' 'behavior expect_exit must be a number, a list, or "nonzero"'
            # shellcheck disable=SC2016 # $f and $p are jq variables.
            check_json "$file" 'all(.evals[]; (.files // []) as $f | all(.assertions[] | select(.type == "unchanged"); .path as $p | any($f[]; . == $p or endswith("/" + $p))))' 'an unchanged path must be one of the eval input files'

            local grader input
            grader="$(jq -r '.grader // empty' "$file")"
            grader="${grader%$'\r'}"
            if [[ -n "$grader" && ! -f "$dir/$grader" ]]; then
                fail "$file: grader $grader does not exist"
            fi
            while IFS= read -r input; do
                # jq on Windows ends lines with CRLF.
                input="${input%$'\r'}"
                [[ -n "$input" ]] || continue
                if [[ ! -f "$dir/$input" ]]; then
                    fail "$file: input file $input does not exist"
                fi
            done < <(jq -r '.evals[].files[]?, (.evals[].assertions[] | select(.type == "unchanged") | .fixture // empty), (.evals[].assertions[] | select(.type == "behavior") | .fixture // empty)' "$file")
        fi
    else
        fail "$dir: evals.json is missing"
    fi

    file="$dir/trigger-evals.json"
    if [[ -f "$file" ]]; then
        if ! jq -e . "$file" >/dev/null 2>&1; then
            fail "$file: not valid JSON"
        else
            check_json "$file" ".skill_name == \"$skill\"" "skill_name must be \"$skill\""
            check_json "$file" '(.queries | type) == "array" and (.queries | length) > 0' 'queries must be a non-empty array'
            check_json "$file" 'all(.queries[]; (.query | type) == "string" and (.should_trigger | type) == "boolean" and (.split == "train" or .split == "test"))' 'every query needs a string query, a boolean should_trigger, and split train or test'
            check_json "$file" 'any(.queries[]; .should_trigger) and any(.queries[]; .should_trigger | not)' 'queries must include both should-trigger and should-not-trigger cases'
        fi
    fi

    file="$dir/noise-floor.json"
    if [[ -f "$file" ]]; then
        check_json "$file" 'to_entries | all(.value.score_delta | type == "number" and . > 0)' 'every mode needs a positive score_delta'
    fi
}

# check_separation BASE_REF - fail when one change touches a skill's evals and its text together.
check_separation() {
    local base="$1" changed skill_dir
    changed="$(git -c core.quotepath=false diff --name-only --no-renames "$base" HEAD)"

    while IFS= read -r skill_dir; do
        [[ -n "$skill_dir" ]] || continue
        if grep -q "^$skill_dir/evals/" <<<"$changed" \
            && grep -Eq "^$skill_dir/(SKILL\.md|references/)" <<<"$changed"; then
            fail "$skill_dir: this change edits both evals/ and SKILL.md or references/; split them into separate PRs"
        fi
    done < <(sed -nE 's#^(plugins/[^/]+/skills/[^/]+)/.*#\1#p' <<<"$changed" | sort -u)
}

main() {
    command -v jq >/dev/null 2>&1 || {
        printf '%s: jq is required but not installed\n' "$SCRIPT_NAME" >&2
        exit 1
    }

    local dir found=0
    for dir in plugins/*/skills/*/evals; do
        [[ -d "$dir" ]] || continue
        found=1
        check_evals_dir "$dir"
    done
    if [[ "$found" -eq 0 ]]; then
        printf '%s: no skill evals found\n' "$SCRIPT_NAME"
    fi

    if [[ $# -ge 1 && -n "$1" ]]; then
        check_separation "$1"
    fi

    if [[ "$status" -eq 0 ]]; then
        printf '%s: ok\n' "$SCRIPT_NAME"
    fi
    exit "$status"
}

main "$@"
