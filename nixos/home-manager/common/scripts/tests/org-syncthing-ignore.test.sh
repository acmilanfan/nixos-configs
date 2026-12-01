#!/usr/bin/env bash
set -euo pipefail

script="$(dirname "$0")/../org-syncthing-ignore.sh"
temp=$(mktemp -d "${TMPDIR:-/tmp}/org-syncthing-test.XXXXXX")
trap 'rm -rf -- "$temp"' EXIT

bash "$script" "$temp/absent"
test ! -e "$temp/absent"

org="$temp/org with spaces"
mkdir -p "$org"
bash "$script" "$org"
printf '/.git\n' > "$temp/expected"
cmp "$temp/expected" "$org/.stignore"
test ! -e "$org/.stfolder"

mkdir "$org/.stfolder"
printf 'marker\n' > "$org/.stfolder/marker"
printf '!/.git\n/custom' > "$org/.stignore"
printf '/.git\n!/.git\n/custom' > "$temp/expected"
bash "$script" "$org"
cmp "$temp/expected" "$org/.stignore"
ln "$org/.stignore" "$temp/previous"
bash "$script" "$org"
test "$temp/previous" -ef "$org/.stignore"
test "$(cat "$org/.stfolder/marker")" = marker

mv "$org/.stignore" "$temp/other"
ln -s "$temp/other" "$org/.stignore"
bash "$script" "$org"
test -L "$org/.stignore"
cmp "$temp/expected" "$temp/other"
unlink "$org/.stignore"
mkdir "$org/.stignore"
bash "$script" "$org"
test -d "$org/.stignore"
echo 'Org Syncthing ignore checks passed'
