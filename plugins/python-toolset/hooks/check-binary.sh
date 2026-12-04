#!/usr/bin/env bash
# SessionStart hook: tell the user, once per session, when this toolset's language server is not on PATH,
# or is older than the toolset needs.
#   check-binary.sh <plugin> <binary> <install command> [minimum major version]
plugin=$1
binary=$2
install=$3
min_major=${4:-}

found=
for name in "$binary" "$binary.cmd" "$binary.exe"; do
  if command -v "$name" >/dev/null 2>&1; then
    found=$name
    break
  fi
done

if [ -z "$found" ]; then
  printf '{"systemMessage": "%s: %s is not on PATH, so it gives no diagnostics. Install it with: %s"}\n' "$plugin" "$binary" "$install"
  exit 0
fi

if [ -n "$min_major" ]; then
  major=$("$found" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n 1 | cut -d. -f1)
  if [ -z "$major" ] || [ "$major" -lt "$min_major" ]; then
    printf '{"systemMessage": "%s: %s is version %s; this toolset needs %s or later. Upgrade it with: %s"}\n' "$plugin" "$binary" "${major:-unknown}" "$min_major" "$install"
  fi
fi
