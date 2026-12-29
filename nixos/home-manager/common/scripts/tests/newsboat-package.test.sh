#!/usr/bin/env bash
# Exercise the installed wrapper with real SQLite files and a disposable reader.
set -euo pipefail
wrapper=${1:?pass the packaged newsboat-sync executable}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" PATH="$work/bin:$PATH"
local_db="$HOME/.local/share/newsboat/cache.db"
remote="$HOME/Nextcloud/newsboat/cache.db"
mkdir -p "$HOME/bin" "$HOME/org" "$(dirname "$remote")"
touch "$HOME/org/rss"
cat > "$HOME/bin/newsboat" <<'SH'
#!/usr/bin/env bash
set -eu
[[ $1 == "--url-file=$HOME/org/rss" && $2 == "--cache-file=$HOME/.local/share/newsboat/cache.db" ]]
sqlite3 "${2#--cache-file=}" "CREATE TABLE IF NOT EXISTS edits(id INTEGER); INSERT INTO edits VALUES ($EDIT);"
exit "$RC"
SH
chmod +x "$HOME/bin/newsboat"

edit() {
  local rc=0
  EDIT=$1 RC=$2 "$wrapper" >"$work/out" 2>&1 || rc=$?
  if [[ $rc != "$3" ]]; then
    cat "$work/out" >&2
    echo "edit $1: expected status $3, got $rc" >&2
    exit 1
  fi
}

edit 1 0 0
cp "$remote" "$work/baseline"
edit 2 42 42
cmp "$remote" "$work/baseline"
edit 3 0 0
cmp "$local_db" "$remote"
[[ $(sqlite3 "$remote" 'SELECT group_concat(id) FROM edits;') == 1,2,3 ]]

edit 4 42 42
sqlite3 "$remote" 'INSERT INTO edits VALUES (5);'
touch -t 202001010000 "$local_db"
cp "$local_db" "$work/local"
cp "$remote" "$work/other"
edit 6 0 1
grep -q 'conflict' "$work/out"
cmp "$local_db" "$work/local"
cmp "$remote" "$work/other"
echo "packaged newsboat-sync preserved pending and divergent edits"
