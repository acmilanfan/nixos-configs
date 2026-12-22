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
second=
if [[ -f "$ignore" ]]; then
  { IFS= read -r first || true; IFS= read -r second || true; } < "$ignore"
  if [[ "${first%$'\r'}" == /.git && "${second%$'\r'}" == /.wd-org-sync ]]; then
    exit 0
  fi
fi

temp=$(mktemp "$org/.stignore.XXXXXX")
trap 'rm -f -- "$temp"' EXIT
if [[ "${first%$'\r'}" == /.git ]]; then
  # Migrate the previous managed header without duplicating /.git.
  {
    head -n 1 -- "$ignore"
    printf '/.wd-org-sync\n'
    tail -n +2 -- "$ignore"
  } > "$temp"
else
  {
    printf '/.git\n/.wd-org-sync\n'
    if [[ -f "$ignore" ]]; then
      cat -- "$ignore"
    fi
  } > "$temp"
fi
mv -f -- "$temp" "$ignore"
