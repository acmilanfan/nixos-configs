#!/usr/bin/env bash
set -euo pipefail

script="$(dirname "$0")/../org-syncthing-ignore.sh"
temp=$(mktemp -d "${TMPDIR:-/tmp}/org-syncthing-test.XXXXXX")
trap 'rm -rf -- "$temp"' EXIT

bash "$script" "$temp/absent"
test ! -e "$temp/absent"

org="$temp/org with spaces"
mkdir -p "$org"
printf '/.git\n' > "$temp/expected"
bash "$script" "$org"
printf '/.git\n/.wd-org-sync\n' > "$temp/expected"
cmp "$temp/expected" "$org/.stignore"
test ! -e "$org/.stfolder"

mkdir "$org/.stfolder"
printf 'marker\n' > "$org/.stfolder/marker"

# Migrate the old single managed rule without duplicating /.git.
printf '/.git\n/custom\n' > "$org/.stignore"
printf '/.git\n/.wd-org-sync\n/custom\n' > "$temp/expected"
bash "$script" "$org"
cmp "$temp/expected" "$org/.stignore"
test "$(cat "$org/.stfolder/marker")" = marker

# An unrelated first rule is kept and both managed rules are prepended.
printf '!/.git\n/custom' > "$org/.stignore"
printf '/.git\n/.wd-org-sync\n!/.git\n/custom' > "$temp/expected"
bash "$script" "$org"
cmp "$temp/expected" "$org/.stignore"

# Already-managed headers are idempotent and preserve the inode.
ln "$org/.stignore" "$temp/previous"
bash "$script" "$org"
test "$temp/previous" -ef "$org/.stignore"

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
