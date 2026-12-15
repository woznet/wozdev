#!/usr/bin/env bash
# project-git - the git command of a project eval: read-only, and confined to the project.
#
# Invoke-SkillEval.ps1 copies this file and a git-env.sh, which sets REAL_GIT, PROJECT_GIT_DIR,
# PROJECT_WORK, and PROJECT_GIT_CONFIG, into a folder beside the agent's directory. A shell function named
# git, loaded through BASH_ENV, runs it. History is read from a copy of
# .git outside the agent's directory, so nothing written to the project's .git can start a program here.
# Paths outside the project are refused, because git diff compares any two files it is given.
set -euo pipefail

refuse() {
    printf 'git: %s\n' "$1" >&2
    exit 129
}

main() {
    local here arg name
    here="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
    # shellcheck source=/dev/null
    . "$here/git-env.sh"

    case "${1:-}" in
        status | log | show | diff) ;;
        *) refuse 'only status, log, show, and diff are available in this project' ;;
    esac
    for arg in "${@:2}"; do
        case "$arg" in
            --ou* | --no-i* | --ext-d* | --textc* | -O*)
                refuse "option $arg is not available in this project"
                ;;
            /* | \\* | [A-Za-z]:[/\\]* | '~'* | .. | ../* | ..\\* | *[/\\].. | *[/\\]..[/\\]*)
                refuse "$arg is outside this project"
                ;;
        esac
    done

    # Settings inherited from the caller could point git elsewhere or start other programs.
    for name in "${!GIT_@}"; do
        unset "$name"
    done
    export GIT_CONFIG_GLOBAL="$PROJECT_GIT_CONFIG" GIT_CONFIG_NOSYSTEM=1 GIT_OPTIONAL_LOCKS=0 MSYS_NO_PATHCONV=1
    exec "$REAL_GIT" --no-pager --git-dir="$PROJECT_GIT_DIR" --work-tree="$PROJECT_WORK" "$@"
}

main "$@"
