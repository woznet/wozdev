---
name: writing-shell
description: 'House style, a script scaffold, and an shfmt (plus ShellCheck when present) format-and-check workflow for high-quality bash and POSIX sh. Use whenever the answer will contain a shell script or the input is one, even if the user never says "bash": writing, reviewing, refactoring, or debugging .sh / .bash files, shebang scripts, install or bootstrap scripts, cron jobs, Docker ENTRYPOINT and CI shell steps, git hooks, Linux admin one-liners turned into scripts, and pasted shell errors. Covers shebang and strict mode, quoting every expansion, [[ ]] vs [ ], $(...) over backticks, arrays, local variables, a main "$@" entry point, mktemp plus trap cleanup, argument parsing, errors to stderr, and POSIX portability checked with shfmt -ln posix. Installs shfmt from its GitHub release binary on Linux or Windows without root or admin when it is missing. Not for PowerShell (use writing-powershell), zsh- or fish-only scripts, or Makefiles.'
---

# Writing Shell

Write bash and POSIX sh scripts that are safe by default, easy to read, and proven clean by `shfmt` - and by `shellcheck` when it is installed.

**Core rule:** Start with a shebang that names the dialect, use strict mode in bash, quote every expansion, put logic in functions called from `main "$@"`, send errors to stderr - then run `shfmt -d -i 4 -ci -bn -ln <bash|posix>` until it prints no diff, and `shellcheck -x` until it is clean when `shellcheck` is on PATH. In a project whose `.editorconfig` sets shfmt keys, use plain `shfmt -d` / `shfmt -w` (no flags) instead, so the project style wins.

## When to Use This Skill

- Writing a new shell script, install/bootstrap script, cron job, git hook, or CI/Docker shell step
- Reviewing, refactoring, or fixing an existing `.sh` / `.bash` file or a pasted script
- Turning a working one-liner into a reusable script
- Making a script portable to `/bin/sh` (dash, BusyBox ash on Alpine)

## Prerequisites

1. Check for shfmt: `shfmt --version`. If it prints a version, skip to the workflow.
2. If it is missing, install it - none of these need root or admin:
   - Linux (amd64 or arm64): `bash <skill-dir>/scripts/install-shfmt.sh` - installs to `~/.local/bin/shfmt` (override with `INSTALL_DIR=...`). Needs bash, `curl` or `wget`, and `sha256sum`.
   - Windows (64-bit): `powershell -NoProfile -ExecutionPolicy Bypass -File <skill-dir>/scripts/Install-Shfmt.ps1` (or `pwsh -NoProfile -File ...`) - installs to `%LOCALAPPDATA%\Programs\shfmt\shfmt.exe` and adds that folder to the user PATH.
   - macOS: `brew install shfmt`. Anywhere with Go: `go install mvdan.cc/sh/v3/cmd/shfmt@latest` (installs to `~/go/bin`).
   - If none of these work (no bash, no network, unsupported platform), don't block: write the script, run `bash -n` / `sh -n`, and tell the user shfmt was unavailable and the format check was skipped.
3. Both scripts install the latest release by default, take a tag such as `v3.15.0` to pin a version, verify the SHA-256 digest GitHub publishes for the asset, and skip the install when `shfmt` is already on PATH unless forced.
4. Re-run `shfmt --version`. If a new shell still cannot find it, call it by the full path the script printed.
5. ShellCheck is optional: use it if `command -v shellcheck` finds it. Do not install it unasked; say in the summary that it was skipped.

## Quick Reference

| Topic        | Do                                                        | Don't                                         |
| ------------ | --------------------------------------------------------- | --------------------------------------------- |
| Shebang      | `#!/usr/bin/env bash` or `#!/bin/sh`, matching the syntax | no shebang, `#!/bin/sh` with bash features    |
| Strict mode  | `set -euo pipefail` (bash), `set -eu` (sh)                | relying on scripts to stop on error by luck   |
| Quoting      | `"$var"`, `"${arr[@]}"`, `"$(cmd)"`                       | bare `$var`, `$@`, `$*` in arguments          |
| Tests        | `[[ ... ]]` in bash, `[ ... ]` in sh                      | `[[` in sh, `==` inside `[ ]`                 |
| Substitution | `$(cmd)`                                                  | backticks                                     |
| Variables    | `local` in functions, `UPPER` only for env/exported       | globals leaking out of functions              |
| Output       | `printf '%s\n' "$x"`, errors via `>&2`                    | `echo -e`, errors on stdout                   |
| Temp files   | `tmp="$(mktemp -d)"` + `trap 'rm -rf "$tmp"' EXIT`        | fixed `/tmp/foo` names, no cleanup            |
| Loops        | `for f in ./*.log`, `while IFS= read -r line`             | `for f in $(ls)`, `read` without `-r`         |
| Commands     | `command -v tool >/dev/null`                              | `which tool`                                  |
| `cd`         | `cd "$dir" \|\| exit 1` (or rely on `set -e`)             | unchecked `cd` before `rm`                    |
| Format       | `shfmt -d -i 4 -ci -bn` until no diff                     | hand-formatted, mixed tabs and spaces         |

## Workflow: Write and Check a Shell Script

1. Pick the dialect. Use bash unless the script must run on `/bin/sh` only (Alpine, minimal containers, `sh -c` contexts) - then write POSIX sh.
2. Start from `references/script-template.sh` for a bash script with usage, an argument loop, `die`, `trap` cleanup, and `main "$@"`. For POSIX sh, change the shebang to `#!/bin/sh`, use `set -eu`, and replace arrays, `[[ ]]`, `local`, and the `printf ' %q'` in `run()` (use `printf ' %s'`) as `references/style-guide.md` describes.
3. Write the logic in small functions; quote every expansion; check every command whose failure matters.
4. Pick the shfmt arguments once and use them for both steps 5 and 6: the house set `-i 4 -ci -bn -ln bash` (`-ln posix` for sh), or no arguments at all inside a project whose `.editorconfig` sets shfmt keys (any flag, `-ln` included, makes shfmt ignore EditorConfig). An EditorConfig `shell_variant` or `language_dialect` overrides the shebang, so for a `#!/bin/sh` script in that mode also run a separate parse check: `shfmt -ln posix script.sh >/dev/null`.
5. Format: `shfmt -w <args> script.sh` - only when you are writing or were asked to edit the file. For a review-only request, run `shfmt -d <args>` and report the diff instead of rewriting the user's file.
6. Check: `shfmt -d <args> script.sh` must print nothing and exit 0. A parse error means the syntax is invalid for that dialect - fix it, do not switch dialects to silence it.
7. Lint when available: `shellcheck -x script.sh`. Fix each finding or, for a deliberate exception, add `# shellcheck disable=SCxxxx` with a reason on the line above.
8. Syntax smoke test: `bash -n script.sh` (or `sh -n`). Run the script with `--help` or a dry run when it is safe to do so.
9. Repeat steps 5-8 until all are clean, then report what ran (and that ShellCheck was skipped, if it was).

## References

Read these on demand - do not load all of them up front.

| File                            | Read when you need                                                   |
| ------------------------------- | -------------------------------------------------------------------- |
| `references/style-guide.md`     | The full rules with rationale, including POSIX sh differences        |
| `references/examples.md`        | Before/after good-vs-bad shell for a concrete pattern                |
| `references/script-template.sh` | A copy-ready bash scaffold (usage, args, `die`, `trap`, `main "$@"`) |
| `references/shfmt-reference.md` | shfmt flags, EditorConfig keys, and ShellCheck usage                 |
| `.editorconfig`                 | The house shfmt settings as EditorConfig, to copy into a project     |
| `scripts/install-shfmt.sh`      | Install shfmt on Linux without root                                  |
| `scripts/Install-Shfmt.ps1`     | Install shfmt on Windows without admin                               |

## Gotchas

- **shfmt formats and parses; it does not lint.** It will happily format `rm -rf $dir/*` with `dir` unset. Quoting, unchecked `cd`, and `read` without `-r` are caught by ShellCheck or by you - review for them even when shfmt is clean.
- **Use `-d`, not `-l`, to check.** `shfmt -l` lists unformatted files but exits 0; `shfmt -d` prints a diff and exits 1, so it works as a gate in CI.
- **`-ln` must match the shebang.** shfmt infers the dialect from the shebang or extension; pass `-ln posix` for `#!/bin/sh` scripts so bash-only *syntax* (`[[`, arrays, `function`, `<<<`) becomes a parse error.
- **A clean `-ln posix` parse is a syntax check, not a portability guarantee.** It still accepts non-POSIX commands and builtin options (`local -a`, `source`, `printf %q`, `echo -e`, `read -a`), and older shfmt releases accept some bash-only syntax. Review against the POSIX table in `references/style-guide.md`, run `shellcheck -s sh` when available, and run the script under the target shell (`dash`, `busybox sh`) when you can.
- **`set -e` has holes.** It is ignored inside `if` conditions, `&&`/`||` chains, and functions called from them, and `local x="$(cmd)"` masks `cmd`'s exit status - declare first (`local x`), then assign (`x="$(cmd)"`).
- **`set -u` and empty arrays.** Bash before 4.4 treats `"${arr[@]}"` on an empty array as unbound; use `${arr[@]+"${arr[@]}"}` if the script must run on old bash (macOS ships 3.2).
- **Windows line endings break scripts.** A CRLF file fails with `$'\r': command not found`. shfmt keeps the line endings it finds, so add `*.sh text eol=lf` to `.gitattributes` and save as LF. On Windows, run scripts through Git Bash or WSL.
- **Never pipe untrusted downloads into a shell.** In install scripts, download to a `mktemp -d` file, verify a checksum, then run or install it.
- **Formatting is not optional.** A script is not done until `shfmt -d` prints nothing and, when present, `shellcheck` reports zero findings.
