# Shell Style Guide

The house rules for bash and POSIX sh, with the reason for each. ShellCheck codes are given where a rule maps to one.

## Contents

- [Dialect and Shebang](#dialect-and-shebang)
- [Strict Mode](#strict-mode)
- [Quoting](#quoting)
- [Tests and Conditionals](#tests-and-conditionals)
- [Variables and Functions](#variables-and-functions)
- [Arrays and Lists](#arrays-and-lists)
- [Input, Output, and Errors](#input-output-and-errors)
- [Temporary Files and Cleanup](#temporary-files-and-cleanup)
- [Arguments](#arguments)
- [External Commands](#external-commands)
- [Layout and Formatting](#layout-and-formatting)
- [POSIX sh Differences](#posix-sh-differences)

## Dialect and Shebang

- Use `#!/usr/bin/env bash` for bash; it finds bash wherever it is installed (macOS Homebrew, NixOS, BSD). Use `#!/bin/sh` only for scripts written in strict POSIX sh.
- Never put bash syntax under `#!/bin/sh`. On Debian, Ubuntu, and Alpine `/bin/sh` is dash or BusyBox ash, which reject `[[`, arrays, and `function`.
- Name files `*.sh` (or no extension for commands on PATH) and make them executable: `chmod +x`.

## Strict Mode

- Bash: `set -euo pipefail` right after the header comment. `-e` stops on an unhandled failure, `-u` makes unset variables an error instead of empty strings, and `pipefail` makes `a | b` fail when `a` fails.
- POSIX sh: `set -eu`. `pipefail` is POSIX only since 2024 and absent from older dash, so don't rely on it.
- Know where `-e` does not fire: inside `if`/`while` conditions, the left side of `&&`/`||`, and anything called from those. Check those failures explicitly.
- `local x="$(cmd)"` (and `export x="$(cmd)"`) returns the status of `local`, not `cmd` (SC2155). Declare, then assign.
- For an expected non-zero exit, say so: `grep -q pattern file || true`, or capture it: `status=0; cmd || status=$?`.

## Quoting

- Quote every parameter expansion and command substitution: `"$var"`, `"${var}"`, `"$(cmd)"`, `"$@"` (SC2086). Unquoted expansions split on whitespace and glob-expand, which breaks on spaces and can delete the wrong files.
- Use `"$@"` to pass arguments through, never `$*` or `$@` unquoted.
- Use single quotes for literal strings and double quotes only when you need expansion.
- Leave `$var` unquoted only on purpose, with a comment, such as when word splitting is the goal.
- Assignments and `[[ ]]` operands don't split, but quote anyway for consistency, except the right side of `=~`, where quoting turns the regex into a literal string.

## Tests and Conditionals

- Bash: `[[ ... ]]`. It does not split words, supports `&&`, `||`, `=~`, and globs, and has fewer traps than `[`.
- POSIX sh: `[ ... ]` with every operand quoted, `=` for string equality (not `==`), and `-a`/`-o` replaced by `[ ] && [ ]`.
- Numbers: `(( count > 3 ))` or `[[ $count -gt 3 ]]` in bash; `[ "$count" -gt 3 ]` in sh.
- Prefer `if cmd; then` over running `cmd` and then testing `$?`.
- `case` beats chains of `elif` string compares.

## Variables and Functions

- Lowercase `snake_case` for script variables; `UPPER_CASE` only for environment variables and constants (`readonly`).
- Declare function variables `local` so they don't leak or clobber globals.
- Define functions as `name() { ... }`; skip the `function` keyword, which is not POSIX.
- Put the code in functions and end the file with `main "$@"`. A file that is only definitions plus one call is easy to read top-down and safe to `source` in tests.
- Default values: `${var:-default}`. Required values: `${var:?message}`.

## Arrays and Lists

- Use bash arrays for lists of arguments or file names: `files+=("$f")`, `"${files[@]}"`, `${#files[@]}`.
- Never build a command in a string and run it unquoted; build an array: `cmd=(rsync -a "$src" "$dst"); "${cmd[@]}"`.
- Read lines into an array with `mapfile -t lines < file` (bash 4+), or a `while IFS= read -r` loop.
- Iterate files with globs, not `ls`: `for f in ./*.log; do [[ -e "$f" ]] || continue; ...; done` (SC2045). For recursive walks use `find ... -exec cmd {} +` (portable), or in bash only `find ... -print0 | while IFS= read -r -d '' f` (`read -d` is not POSIX; dash rejects it).

## Input, Output, and Errors

- Use `printf '%s\n' "$x"` for data; `echo` handles `-n`, `-e`, and backslashes differently from shell to shell. `echo` is fine for fixed messages.
- Send errors, warnings, and progress to stderr (`>&2`) so stdout stays clean for data and pipes.
- A `die()` helper prints `scriptname: error: message` to stderr and exits non-zero.
- Exit codes: 0 for success, 1 for a general failure, 2 for usage errors. Document anything else.
- Read lines with `while IFS= read -r line` (SC2162). Without `-r`, backslashes are eaten; without `IFS=`, leading spaces are stripped.
- Heredocs: `<<'EOF'` when the body must not expand, `<<EOF` when it should, and `<<-EOF` only with tab indentation.

## Temporary Files and Cleanup

- Create temp files with `mktemp` or `mktemp -d`; never hard-code `/tmp/name`, which races and is a symlink-attack target.
- Register cleanup right after creating the resource: `trap 'rm -rf "$work_dir"' EXIT`. `EXIT` fires on normal exit, `exit`, and `set -e` failures.
- Guard destructive commands: `rm -rf -- "${dir:?}/"*` fails loudly if `dir` is empty instead of wiping `/`.

## Arguments

- Provide `-h`/`--help` that prints usage to stdout and exits 0. Usage errors print usage to stderr and exit 2.
- For short options only, `getopts` is POSIX and robust. For long options, use a `while [[ $# -gt 0 ]]; do case "$1" in ... esac; shift; done` loop (see `script-template.sh`).
- Check that an option's value exists before `shift` (`[[ $# -ge 2 ]] || die ...`).
- Support `--` to end options, and pass `--` to commands receiving user paths: `rm -- "$file"`, `cp -- "$a" "$b"`.
- Offer `--dry-run` for scripts that change things; route the changing commands through a `run` helper that prints instead of running.

## External Commands

- Check dependencies up front with `command -v tool >/dev/null 2>&1 || die ...`. Avoid `which`, which is not standard and differs between systems.
- Check `cd`: `cd "$dir" || die "cannot cd to $dir"` (SC2164). Prefer a subshell `( cd "$dir" && ... )` over `cd` back and forth.
- Downloads: `curl -fsSL` (`-f` fails on HTTP errors). Save to a temp file, verify a checksum, then use it. Never `curl ... | sh` in scripts you ship.
- Avoid parsing `ls` output, and use `"$(cmd)"` rather than backticks (SC2006); `$(...)` nests and reads clearly.
- Use `$(( ))` for arithmetic, not `expr` or `let`.

## Layout and Formatting

- shfmt owns whitespace: 4-space indents, indented `case` items (`-ci`), and `&&`, `||`, `|` starting continuation lines (`-bn`). Don't hand-align.
- Order: shebang, header comment (purpose and usage), `set` line, constants, globals, functions, then `main "$@"` last.
- Keep lines under about 100 characters; break long pipelines after `|` or before `&&` with shfmt's `-bn` style.
- Comment the *why*, not the *what*. Each function that is not self-evident gets a one-line comment with its arguments.

## POSIX sh Differences

When the script must run under `/bin/sh` (dash, BusyBox ash):

| Bash                       | POSIX sh replacement                                    |
| -------------------------- | ------------------------------------------------------- |
| `[[ a == b ]]`             | `[ "$a" = "$b" ]`                                       |
| `[[ $x =~ re ]]`           | `case "$x" in pattern) ... esac` or `expr`/`grep -E`    |
| arrays                     | `set -- "$@" "$item"` to build the positional list      |
| `local var`                | widely supported by dash/ash but not POSIX; prefix names or use a subshell function `f() ( ... )` |
| `$(( i++ ))`               | `i=$((i + 1))`                                          |
| `function f { }`           | `f() { }`                                               |
| `<<< "$str"`               | `printf '%s\n' "$str" \|`                               |
| `source file`              | `. ./file`                                              |
| `echo -e`                  | `printf`                                                |
| `set -o pipefail`          | check each stage, or avoid pipelines whose failure matters |
| `read -a`, `mapfile`       | `while IFS= read -r line` loop                          |
| `read -d ''` with `-print0` | `find ... -exec cmd {} +`                              |
| `printf '%q'`              | `printf '%s'` (or a quoting helper using `sed`)         |

`shfmt -ln posix -d script.sh` is a syntax check: bash-only syntax becomes a parse error, but non-POSIX commands and builtin options (`local -a`, `source`, `printf %q`, `echo -e`) still parse. Review against the table above, run `shellcheck -s sh` when it is available, and run the script under the target shell (`dash`, `busybox sh`) when you can.
