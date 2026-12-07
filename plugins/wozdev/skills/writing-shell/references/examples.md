# Shell Examples

Before/after pairs for the patterns models and people get wrong most often.

## Unquoted Expansions

Bad - splits on spaces and expands globs; `rm` can hit the wrong files:

```bash
backup_dir=$HOME/My Backups
rm -rf $backup_dir/*
cp $@ $backup_dir
```

Good:

```bash
backup_dir="$HOME/My Backups"
rm -rf -- "${backup_dir:?}/"*
cp -- "$@" "$backup_dir"
```

## Backticks and Masked Exit Codes

Bad:

```bash
get_version() {
    local version=`git describe --tags`
    echo $version
}
```

Good - `$(...)` nests cleanly, declaring before assigning keeps `git`'s exit status visible, and an explicit `|| return` propagates it even when the function itself runs inside `$(...)`, where bash turns `set -e` off:

```bash
get_version() {
    local version
    version="$(git describe --tags)" || return
    printf '%s\n' "$version"
}
```

## Unchecked cd

Bad - if `cd` fails, `rm` runs in the current directory:

```bash
cd $build_dir
rm -rf *
```

Good:

```bash
cd "$build_dir" || die "cannot cd to $build_dir"
rm -rf -- ./*
```

Better - a subshell leaves the caller's directory alone:

```bash
(
    cd "$build_dir" || exit 1
    rm -rf -- ./*
)
```

## Looping Over Files

Bad - breaks on spaces, newlines, and empty directories:

```bash
for f in $(ls *.log); do
    gzip $f
done
```

Good:

```bash
for f in ./*.log; do
    [[ -e "$f" ]] || continue
    gzip -- "$f"
done
```

Recursive, safe for any file name (bash only - `read -d` is not POSIX):

```bash
find "$log_dir" -type f -name '*.log' -print0 \
    | while IFS= read -r -d '' f; do
        gzip -- "$f"
    done
```

Portable (POSIX sh), letting `find` run the command:

```sh
find "$log_dir" -type f -name '*.log' -exec gzip -- {} +
```

## Reading Lines

Bad - eats backslashes and leading whitespace:

```bash
cat hosts.txt | while read line; do
    ping -c 1 $line
done
```

Good:

```bash
# `|| [[ -n "$host" ]]` keeps a final line that has no trailing newline.
while IFS= read -r host || [[ -n "$host" ]]; do
    [[ -n "$host" ]] || continue
    ping -c 1 -- "$host"
done <hosts.txt
```

## Building a Command

Bad - quoting inside the string is lost when it is expanded:

```bash
opts="-a --exclude '*.tmp'"
rsync $opts "$src" "$dst"
```

Good:

```bash
opts=(-a --exclude '*.tmp')
if [[ "$dry_run" -eq 1 ]]; then
    opts+=(--dry-run)
fi
rsync "${opts[@]}" "$src" "$dst"
```

## Temporary Files

Bad:

```bash
curl -s $url > /tmp/installer.sh
sh /tmp/installer.sh
```

Good - unique temp dir, cleaned up on any exit, HTTP errors fail, checksum verified:

```bash
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

curl -fsSL -o "$work_dir/tool.tar.gz" "$url"
printf '%s  %s\n' "$expected_sha256" "$work_dir/tool.tar.gz" | sha256sum -c -
tar -xzf "$work_dir/tool.tar.gz" -C "$work_dir"
```

## Errors and Exit Codes

Bad - error on stdout, success exit code:

```bash
if [ ! -f "$config" ]; then
    echo "config missing"
    exit
fi
```

Good:

```bash
die() {
    printf '%s: error: %s\n' "${0##*/}" "$1" >&2
    exit "${2:-1}"
}

[[ -f "$config" ]] || die "config not found: $config"
```

## Bash to POSIX sh

Bash:

```bash
#!/usr/bin/env bash
set -euo pipefail
if [[ "$os" == "alpine" && -n "${packages[*]}" ]]; then
    apk add "${packages[@]}"
fi
```

POSIX sh - no arrays, `[ ]` with `=`, `set -- ...` for the list:

```sh
#!/bin/sh
set -eu
set -- curl ca-certificates
if [ "$os" = "alpine" ] && [ "$#" -gt 0 ]; then
    apk add "$@"
fi
```

## shfmt House Style

Before `shfmt -i 4 -ci -bn`:

```bash
case "$1" in
-v) verbose=1;;
*) usage; exit 2;;
esac
[ -n "$a" ] &&
  [ -n "$b" ] && run
```

After:

```bash
case "$1" in
    -v) verbose=1 ;;
    *)
        usage; exit 2
        ;;
esac
[ -n "$a" ] \
    && [ -n "$b" ] && run
```
