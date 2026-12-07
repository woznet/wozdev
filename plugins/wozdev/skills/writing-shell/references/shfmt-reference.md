# shfmt and ShellCheck Reference

## shfmt Commands

| Command                                  | What it does                                                       |
| ---------------------------------------- | ------------------------------------------------------------------ |
| `shfmt -d -i 4 -ci -bn file.sh`          | Print a diff of needed changes; exit 1 if any. Use as the check.   |
| `shfmt -w -i 4 -ci -bn file.sh`          | Rewrite the file in place.                                         |
| `shfmt -l -i 4 -ci -bn .`                | List files under `.` that need formatting (exit 0 regardless).     |
| `shfmt -f .`                             | List the shell files shfmt would process under `.`.                |
| `shfmt -ln posix -d file.sh`             | Parse as POSIX sh; bash-only syntax errors (not a full portability check). |
| `shfmt --version`                        | Print the version.                                                 |

Given a directory, shfmt walks it and picks files by `.sh`/`.bash` extension or a shell shebang, skipping hidden folders such as `.git`.

## Flags

| Flag                       | Meaning                                                              | House |
| -------------------------- | -------------------------------------------------------------------- | ----- |
| `-i N`                     | Indent with N spaces; `0` (default) means tabs                       | `4`   |
| `-ci`                      | Indent `case` items under `case`                                     | on    |
| `-bn`                      | Put `&&`, `\|\|`, and `\|` at the start of continuation lines        | on    |
| `-sr`                      | Space after redirect operators (`> file`)                            | off   |
| `-kp`                      | Keep column alignment padding                                        | off   |
| `-fn`                      | Function opening brace on the next line                              | off   |
| `-bl`                      | `{`, `then`, and `do` on their own lines (v3.15+)                    | off   |
| `-s`                       | Simplify code (for example `$(( $a ))` to `$(( a ))`)               | optional |
| `-mn`                      | Minify (strip comments and whitespace); never for source files       | off   |
| `-ln bash\|posix\|mksh\|bats\|zsh` | Language dialect; default is inferred from shebang and extension | match shebang |
| `-d`, `-w`, `-l`           | Diff, write in place, list                                           | `-d` to check |

## EditorConfig

When no formatting flags are passed, shfmt reads `.editorconfig` from the file's folder upward. The house settings:

```ini
[*.{sh,bash}]
indent_style = space
indent_size = 4
switch_case_indent = true
binary_next_line = true
```

Other keys: `space_redirects`, `keep_padding`, `function_next_line`, `simplify`, `shell_variant` (`bash`, `posix`, ...). Any parser or printer flag on the command line (including `-ln`) makes shfmt ignore EditorConfig entirely, so use either flags or the file, not a mix. Inside a project with its own `.editorconfig` shfmt keys, run plain `shfmt -d` / `shfmt -w` and follow the project.

## Exit Codes

- `0` - success, nothing to change (with `-d`)
- `1` - formatting differences found (with `-d`), or a parse error
- Parse errors print `file:line:col: message` to stderr.

## ShellCheck (Optional)

Use it only when `command -v shellcheck` finds it.

| Command                          | What it does                                              |
| -------------------------------- | --------------------------------------------------------- |
| `shellcheck -x file.sh`          | Lint, following `source`d files                          |
| `shellcheck -s sh file.sh`       | Lint as POSIX sh regardless of shebang                    |
| `shellcheck -S warning file.sh`  | Report warnings and errors only (skip info and style)     |
| `shellcheck -f diff file.sh`     | Print auto-fixes as a diff (apply with `git apply`)       |

Suppress a finding only when it is deliberate, on the line above, with a reason:

```bash
# shellcheck disable=SC2086 # word splitting of $flags is intended
gcc $flags -o app main.c
```

Common codes: SC2086 (unquoted expansion), SC2155 (declare and assign separately), SC2164 (unchecked `cd`), SC2162 (`read` without `-r`), SC2045 (iterating over `ls`), SC2006 (backticks), SC2046 (unquoted `$(...)`), SC3010+ (bashisms in sh).
