#!/usr/bin/env bash
# Install shfmt from its GitHub release binary on 64-bit Linux (amd64 or arm64), no root needed.
#
# Usage: install-shfmt.sh [--force] [VERSION]
#   VERSION      Release tag such as v3.15.0 (default: the latest release)
#   --force      Install even when shfmt is already on PATH
#   INSTALL_DIR  Environment variable for the target folder (default: ~/.local/bin)
set -euo pipefail

repo='https://github.com/mvdan/sh'
api='https://api.github.com/repos/mvdan/sh'
install_dir="${INSTALL_DIR:-$HOME/.local/bin}"
# Make a relative INSTALL_DIR absolute so the PATH hint below stays valid from any directory.
case "$install_dir" in
    /*) ;;
    *) install_dir="$PWD/$install_dir" ;;
esac
version='latest'
force=0

for arg in "$@"; do
    case "$arg" in
        --force) force=1 ;;
        -h | --help)
            sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) version="$arg" ;;
    esac
done

if [[ "$force" -eq 0 ]] && command -v shfmt >/dev/null 2>&1; then
    echo "shfmt is already installed: $(command -v shfmt) ($(shfmt --version))"
    exit 0
fi

if [[ "$(uname -s)" != 'Linux' ]]; then
    echo "error: this installer supports Linux only, not $(uname -s)" >&2
    exit 1
fi
case "$(uname -m)" in
    x86_64 | amd64) arch='amd64' ;;
    aarch64 | arm64) arch='arm64' ;;
    *)
        echo "error: unsupported architecture $(uname -m); expected x86_64 or aarch64" >&2
        exit 1
        ;;
esac

# fetch URL [OUTFILE] - download with curl, falling back to wget.
fetch() {
    if command -v curl >/dev/null 2>&1; then
        if [[ $# -eq 2 ]]; then curl -fsSL -o "$2" "$1"; else curl -fsSL "$1"; fi
    elif command -v wget >/dev/null 2>&1; then
        if [[ $# -eq 2 ]]; then wget -qO "$2" "$1"; else wget -qO- "$1"; fi
    else
        echo 'error: curl or wget is required' >&2
        exit 1
    fi
}

if [[ "$version" = 'latest' ]]; then
    version="$(fetch "$api/releases/latest" | grep -o '"tag_name": *"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/')"
fi
if ! [[ "$version" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: '$version' is not a release tag like v3.15.0" >&2
    exit 1
fi
version="v${version#v}"

asset="shfmt_${version}_linux_${arch}"
url="$repo/releases/download/$version/$asset"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# The release API lists each asset's SHA-256 as "digest": "sha256:<hex>" right after its name.
release_json="$(fetch "$api/releases/tags/$version")"
expected="$(printf '%s\n' "$release_json" | tr ',' '\n' \
    | awk -v name="\"$asset\"" '
        $0 ~ "\"name\": *" name { found = 1 }
        found && !done && /"digest":/ {
            if (sub(/.*"sha256:/, "")) { sub(/".*/, ""); print tolower($0) }
            done = 1
        }')"
# awk reads to the end instead of exiting early, so the pipeline never sees SIGPIPE under pipefail.
if ! [[ "$expected" =~ ^[0-9a-f]{64}$ ]]; then
    echo "error: no valid SHA-256 digest found for $asset in release $version" >&2
    exit 1
fi

echo "Downloading $url"
fetch "$url" "$work_dir/shfmt"

actual="$(sha256sum "$work_dir/shfmt" | awk '{ print $1 }')"
if [[ "$expected" != "$actual" ]]; then
    echo "error: SHA-256 mismatch for $asset (expected $expected, got $actual)" >&2
    exit 1
fi

mkdir -p "$install_dir"
install -m 0755 "$work_dir/shfmt" "$install_dir/shfmt"
echo "Installed shfmt $("$install_dir/shfmt" --version) to $install_dir/shfmt"

case ":$PATH:" in
    *":$install_dir:"*) ;;
    *)
        echo "warning: $install_dir is not on PATH. Add it with:" >&2
        echo "  export PATH=\"$install_dir:\$PATH\"" >&2
        ;;
esac
