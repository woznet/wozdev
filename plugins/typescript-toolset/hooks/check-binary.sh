#!/usr/bin/env bash
# SessionStart hook: tell the user, once per session, when this toolset's language server is not on PATH.
#   check-binary.sh <plugin> <binary> <install command>
plugin=$1
binary=$2
install=$3

if command -v "$binary" >/dev/null 2>&1 || command -v "$binary.cmd" >/dev/null 2>&1 || command -v "$binary.exe" >/dev/null 2>&1; then
  exit 0
fi

printf '{"systemMessage": "%s: %s is not on PATH, so it gives no diagnostics. Install it with: %s"}\n' "$plugin" "$binary" "$install"
