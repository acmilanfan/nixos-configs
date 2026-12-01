#!/usr/bin/env bash
set -euo pipefail

org=${1:?Pass the Org folder path}
[[ -d "$org" ]] || exit 0
ignore="$org/.stignore"

if [[ -L "$ignore" || ( -e "$ignore" && ! -f "$ignore" ) ]]; then
  printf 'Skipping Org Syncthing ignore: not a regular file: %s\n' "$ignore" >&2
  exit 0
fi

first=
if [[ -f "$ignore" ]]; then
  IFS= read -r first < "$ignore" || true
  [[ "${first%$'\r'}" != /.git ]] || exit 0
fi

temp=$(mktemp "$org/.stignore.XXXXXX")
trap 'rm -f -- "$temp"' EXIT
{
  printf '/.git\n'
  if [[ -f "$ignore" ]]; then
    cat -- "$ignore"
  fi
} > "$temp"
mv -f -- "$temp" "$ignore"
