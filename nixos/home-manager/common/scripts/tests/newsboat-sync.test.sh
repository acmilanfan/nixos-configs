#!/usr/bin/env bash
# Stubbed regression tests for nixos/home-manager/common/newsboat-sync.sh.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../../../.." && pwd)
SOURCE="$ROOT/nixos/home-manager/common/newsboat-sync.sh"
RSS="$ROOT/nixos/home-manager/common/rss.nix"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/newsboat-sync-test.XXXXXX") || exit 1
trap 'rm -rf -- "$WORK"' EXIT

SHIM="$WORK/shim"
HOME="$WORK/home"
LOG="$WORK/log"
OUT="$WORK/out"
mkdir -p "$SHIM" "$HOME"
export HOME LOG OUT
export SYNC_DB="$HOME/Nextcloud/newsboat/cache.db"
export LOCAL_DB="$HOME/.local/share/newsboat/cache.db"

REAL_CP=$(command -v cp)
REAL_MV=$(command -v mv)
REAL_LN=$(command -v ln)
# The installed wrapper gets GNU coreutils by absolute path from rss.nix.
# In this standalone fixture the shims forward to the tools on PATH.
if ! "$REAL_MV" --help 2>/dev/null | grep -F -- '--exchange' >/dev/null; then
  echo 'newsboat-sync tests require GNU coreutils with mv --exchange on PATH' >&2
  exit 1
fi

cat > "$SHIM/flock" <<'SH'
#!/usr/bin/env bash
exit "${FLOCK_RC:-0}"
SH

cat > "$SHIM/sqlite3" <<'SH'
#!/usr/bin/env bash
printf 'sqlite3 %s\n' "$*" >> "$LOG"
if [ -z "${1:-}" ] || [ ! -f "$1" ]; then
  echo "Error: unable to open database" >&2
  exit 1
fi
# SQLite accepts a zero-length file as a new database.
if [ ! -s "$1" ] || grep -q '^SQLITE_OK' "$1"; then
  printf 'ok\n'
else
  printf '*** in database main ***\n'
fi
SH

cat > "$SHIM/cp" <<SH
#!/usr/bin/env bash
printf 'cp %s\\n' "\$*" >> "\$LOG"
last=""
for arg in "\$@"; do last=\$arg; done
if [ -n "\${FAIL_CP_DEST_MATCH:-}" ] && [[ \$last == *"\$FAIL_CP_DEST_MATCH"* ]]; then
  echo "cp stub: simulated failure" >&2
  exit 1
fi
"$REAL_CP" "\$@" || exit 1
case "\${DURING_STAGE:-}" in
  lock) echo "\$PPID" > "\$LOCAL_DB.lock" ;;
  edit) echo 'concurrent edit' >> "\$LOCAL_DB" ;;
esac
SH

for operation in mv ln; do
  cat > "$SHIM/$operation" <<SH
#!/usr/bin/env bash
printf '$operation %s\\n' "\$*" >> "\$LOG"
last=""
for arg in "\$@"; do last=\$arg; done
if [ -n "\${FAIL_MV_DEST_MATCH:-}" ] && [[ \$last == *"\$FAIL_MV_DEST_MATCH"* ]]; then
  echo "mv stub: simulated failure" >&2
  exit 1
fi
if [ "\${RACE_PUBLICATION:-}" = 1 ] && [ "\$last" = "\$SYNC_DB" ]; then
  # Replace the directory entry after the last preflight check.
  printf 'SQLITE_OK competing publication\n' > "\$SYNC_DB.other"
  "$REAL_MV" -f "\$SYNC_DB.other" "\$SYNC_DB" || exit 1
fi
if [ "$operation" = ln ]; then exec "$REAL_LN" "\$@"; fi
exec "$REAL_MV" "\$@"
SH
done

cat > "$SHIM/newsboat" <<'SH'
#!/usr/bin/env bash
printf 'newsboat %s\n' "$*" >> "$LOG"
cache=""
for arg in "$@"; do
  case "$arg" in --cache-file=*) cache=${arg#*=} ;; esac
done
if [ -z "$cache" ]; then
  echo "newsboat stub: missing --cache-file" >&2
  exit 64
fi
if [ "${NEWSBOAT_NO_CACHE:-0}" = 1 ]; then
  :
elif [ -n "${NEWSBOAT_CORRUPT:-}" ]; then
  printf 'NOT_A_DATABASE\n' > "$cache"
elif [ -n "${NEWSBOAT_APPEND:-}" ]; then
  printf '%s\n' "$NEWSBOAT_APPEND" >> "$cache"
fi
if [ -n "${NEWSBOAT_REMOTE_APPEND:-}" ] && [ -n "${SYNC_DB:-}" ]; then
  printf '%s\n' "$NEWSBOAT_REMOTE_APPEND" >> "$SYNC_DB"
fi
exit "${NEWSBOAT_RC:-0}"
SH

chmod +x "$SHIM"/*
PATH="$SHIM:$PATH"
export PATH

sed -e "s|@flock@|$SHIM/flock|g" \
    -e "s|@sqlite3@|$SHIM/sqlite3|g" \
    -e 's|@coreutils@/||g' \
    "$SOURCE" > "$WORK/newsboat-sync"

fail() {
  echo "FAIL: $*" >&2
  if [ -f "$OUT" ]; then cat "$OUT" >&2; fi
  exit 1
}

reset() {
  rm -rf -- "$HOME"
  mkdir -p "$HOME/.local/share/newsboat" "$HOME/Nextcloud/newsboat" \
    "$HOME/.cache/newsboat-sync" "$HOME/org"
  : > "$HOME/org/rss"
  : > "$LOG"
  : > "$OUT"
  unset FAIL_CP_DEST_MATCH FAIL_MV_DEST_MATCH NEWSBOAT_APPEND RACE_PUBLICATION \
    NEWSBOAT_REMOTE_APPEND NEWSBOAT_CORRUPT NEWSBOAT_NO_CACHE NEWSBOAT_RC FLOCK_RC
}

run_sync() {
  bash "$WORK/newsboat-sync" "$@" >"$OUT" 2>&1
}

require_fail() {
  local label=$1
  if run_sync; then
    fail "$label: expected non-zero exit"
  fi
}

require_ok() {
  local label=$1
  if ! run_sync; then
    fail "$label: expected success"
  fi
}

# Successful push of a newer local cache when no synced copy exists yet.
reset
printf 'SQLITE_OK local-v1\n' > "$LOCAL_DB"
NEWSBOAT_APPEND='newsboat-v2' require_ok "successful push"
grep -q 'SQLITE_OK local-v1' "$SYNC_DB" || fail "empty-sync push lost local data"
grep -q 'newsboat-v2' "$SYNC_DB" || fail "empty-sync push missed newsboat update"
grep -q 'pushed local cache' "$OUT" || fail "successful push was not reported"

# Successful pull stages and verifies the synced copy before making it local,
# then pushes the updated local cache back.
reset
printf 'SQLITE_OK local-old\n' > "$LOCAL_DB"
touch -t 202001010000 "$LOCAL_DB"
printf 'SQLITE_OK synced-new\n' > "$SYNC_DB"
NEWSBOAT_APPEND='local-edit' require_ok "successful pull/push"
grep -q 'pulled fresh cache' "$OUT" || fail "successful pull was not reported"
grep -q 'pushed local cache' "$OUT" || fail "push after successful pull was not reported"
grep -q 'SQLITE_OK synced-new' "$LOCAL_DB" || fail "local cache was not replaced by the synced copy"
grep -q 'local-edit' "$LOCAL_DB" || fail "newsboat did not update the local cache"
grep -q 'local-edit' "$SYNC_DB" || fail "updated local cache was not pushed"
if [ -e "$LOCAL_DB.part" ] || [ -e "$SYNC_DB.part" ]; then
  fail "staging files were left behind"
fi

# A failed newer-cache pull must report the error, keep the old local cache,
# and refuse to upload it over the newer synced copy.
reset
printf 'SQLITE_OK local-old\n' > "$LOCAL_DB"
touch -t 202001010000 "$LOCAL_DB"
printf 'SQLITE_OK synced-new\n' > "$SYNC_DB"
FAIL_CP_DEST_MATCH='.local/share/newsboat/cache.db' \
  NEWSBOAT_APPEND='local-edit' require_fail "newer cache pull failure"
[ "$(cat "$SYNC_DB")" = 'SQLITE_OK synced-new' ] ||
  fail "failed pull overwrote the newer synced cache"
grep -q 'SQLITE_OK local-old' "$LOCAL_DB" || fail "failed pull damaged the local cache"
if grep -q 'pulled fresh cache' "$OUT"; then fail "failed pull was reported as fresh"; fi
if grep -q 'pushed local cache' "$OUT"; then fail "failed pull still uploaded"; fi
grep -qi 'error\|failed' "$OUT" || fail "failed pull did not report an error"
require_ok "retry after failed pull"
grep -q 'synced-new' "$LOCAL_DB" || fail "stale local edits won on retry after failed pull"

reset
printf 'SQLITE_OK local-old\n' > "$LOCAL_DB"
touch -t 202001010000 "$LOCAL_DB"
: > "$SYNC_DB"
require_fail "empty remote is not a cache"
grep -q 'local-old' "$LOCAL_DB" || fail "empty remote replaced the local cache"

# A remote update while newsboat is running must prevent overwriting it.
reset
printf 'SQLITE_OK local-old\n' > "$LOCAL_DB"
touch -t 202001010000 "$LOCAL_DB"
printf 'SQLITE_OK synced-new\n' > "$SYNC_DB"
NEWSBOAT_APPEND='local-edit' NEWSBOAT_REMOTE_APPEND='remote-update' \
  require_fail "remote change while reading"
grep -q 'remote-update' "$SYNC_DB" || fail "remote update was lost"
if grep -q 'local-edit' "$SYNC_DB"; then fail "local cache overwrote a concurrent remote update"; fi
if grep -q 'pushed local cache' "$OUT"; then fail "concurrent remote change still uploaded"; fi
grep -qi 'error\|changed\|refus' "$OUT" || fail "concurrent remote change was not reported"
touch -t 202001010000 "$SYNC_DB"
require_fail "unresolved conflict on subsequent launch"
grep -q 'remote-update' "$SYNC_DB" || fail "retry lost remote update"
grep -q 'local-edit' "$LOCAL_DB" || fail "retry lost local edit"

# A corrupt synced cache must not replace the local cache or be pushed over.
reset
printf 'SQLITE_OK local-old\n' > "$LOCAL_DB"
touch -t 202001010000 "$LOCAL_DB"
printf 'NOT_A_DATABASE\n' > "$SYNC_DB"
NEWSBOAT_APPEND='local-edit' require_fail "corrupt synced cache"
[ "$(cat "$SYNC_DB")" = 'NOT_A_DATABASE' ] ||
  fail "corrupt synced cache was overwritten by local data"
grep -q 'SQLITE_OK local-old' "$LOCAL_DB" || fail "corrupt synced cache replaced local data"
if grep -q 'pulled fresh cache' "$OUT"; then fail "corrupt cache was reported as fresh"; fi
if grep -q 'pushed local cache' "$OUT"; then fail "corrupt cache was uploaded over"; fi
grep -qi 'malformed\|integrity\|refus' "$OUT" || fail "corrupt cache warning missing"

# A failed pull reports failure even when newsboat did not create a local
# cache to upload.
reset
printf 'NOT_A_DATABASE\n' > "$SYNC_DB"
NEWSBOAT_NO_CACHE=1 require_fail "failed pull without local cache"
grep -q 'malformed\|integrity' "$OUT" || fail "corrupt cache without local was not reported"
[ ! -e "$LOCAL_DB" ] || fail "test fixture unexpectedly created a local cache"

# A local cache made malformed by newsboat is not uploaded.
reset
printf 'SQLITE_OK local-old\n' > "$LOCAL_DB"
printf 'SQLITE_OK synced-old\n' > "$SYNC_DB"
touch -t 202001010000 "$SYNC_DB"
NEWSBOAT_CORRUPT=1 require_fail "corrupt local cache"
[ "$(cat "$SYNC_DB")" = 'SQLITE_OK synced-old' ] ||
  fail "corrupt local cache overwrote the synced copy"
grep -q 'malformed' "$OUT" || fail "corrupt local cache was not reported"

for change in lock edit; do
  reset
  printf 'SQLITE_OK local-new\n' > "$LOCAL_DB"
  printf 'SQLITE_OK synced-old\n' > "$SYNC_DB"
  touch -t 202001010000 "$SYNC_DB"
  DURING_STAGE=$change require_fail "another local writer during upload: $change"
  grep -q 'synced-old' "$SYNC_DB" || fail "published a stale snapshot after $change"
done
reset
printf 'SQLITE_OK local-old\n' > "$LOCAL_DB"
touch -t 202001010000 "$LOCAL_DB"
printf 'SQLITE_OK synced-new\n' > "$SYNC_DB"
DURING_STAGE=lock require_fail "another local writer during pull"
grep -q 'local-old' "$LOCAL_DB" || fail "replaced an open local cache"

# A push copy failure is reported and does not leave a partial synced copy.
reset
printf 'SQLITE_OK local-new\n' > "$LOCAL_DB"
printf 'SQLITE_OK synced-old\n' > "$SYNC_DB"
touch -t 202001010000 "$SYNC_DB"
FAIL_CP_DEST_MATCH='Nextcloud/newsboat/cache.db' \
  require_fail "push copy failure"
[ "$(cat "$SYNC_DB")" = 'SQLITE_OK synced-old' ] ||
  fail "failed push damaged the synced copy"
if grep -q 'pushed local cache' "$OUT"; then fail "failed push was reported as success"; fi
grep -qi 'failed\|error' "$OUT" || fail "failed push did not report an error"

# A failed rename into place also reports an error and keeps the old copy.
reset
printf 'SQLITE_OK local-new\n' > "$LOCAL_DB"
printf 'SQLITE_OK synced-old\n' > "$SYNC_DB"
touch -t 202001010000 "$SYNC_DB"
FAIL_MV_DEST_MATCH='Nextcloud/newsboat/cache.db' \
  require_fail "push rename failure"
[ "$(cat "$SYNC_DB")" = 'SQLITE_OK synced-old' ] ||
  fail "failed push rename damaged the synced copy"
grep -qi 'failed\|error' "$OUT" || fail "failed push rename did not report an error"

# Even a failing Newsboat can edit the local DB. Never publish that session.
reset
printf 'SQLITE_OK before\n' > "$SYNC_DB"
NEWSBOAT_APPEND='partial edit' NEWSBOAT_RC=42 run_sync
[ "$?" -eq 42 ] || fail "lost Newsboat exit status"
grep -q 'partial edit' "$LOCAL_DB" || fail "lost partial local edit"
[ "$(cat "$SYNC_DB")" = 'SQLITE_OK before' ] || fail "published after exit 42"
if grep -q '\.push\.' "$LOG"; then fail "staged upload after exit 42"; fi
printf 'SQLITE_OK advanced\n' > "$SYNC_DB"
touch -t 202001010000 "$LOCAL_DB"
require_fail "retry after exit 42 and remote change"
grep -q 'partial edit' "$LOCAL_DB" || fail "retry lost partial local edit"

reset
printf 'SQLITE_OK before\n' > "$SYNC_DB"
NEWSBOAT_APPEND='partial edit' NEWSBOAT_REMOTE_APPEND='cloud edit' NEWSBOAT_RC=42 run_sync
[ "$?" -eq 42 ] || fail "concurrent edit masked Newsboat exit status"
[ -f "$HOME/.cache/newsboat-sync/conflict" ] || fail "exit 42 hid concurrent edit"
grep -q 'cloud edit' "$SYNC_DB" || fail "exit 42 lost cloud edit"

# If the baseline cannot be recorded, stop before the first local edit.
reset
printf 'SQLITE_OK before\n' > "$LOCAL_DB"
FAIL_MV_DEST_MATCH='.pending' NEWSBOAT_APPEND='unsafe edit' require_fail "cannot persist baseline"
[ "$(cat "$LOCAL_DB")" = 'SQLITE_OK before' ] || fail "edited without persistent baseline"

# Failed publication followed by a newer remote must stop before pull or open.
reset
printf 'SQLITE_OK baseline\n' > "$SYNC_DB"
FAIL_CP_DEST_MATCH='.push.' NEWSBOAT_APPEND='unpublished edit' require_fail "failed staging"
printf 'SQLITE_OK new remote\n' > "$SYNC_DB"
touch -t 202001010000 "$LOCAL_DB"
: > "$LOG"
run_sync
rc=$?
grep -q 'unpublished edit' "$LOCAL_DB" || fail "retry lost unpublished local edit"
[ "$(cat "$SYNC_DB")" = 'SQLITE_OK new remote' ] || fail "retry lost remote edit"
[ "$rc" -ne 0 ] && [ -f "$HOME/.cache/newsboat-sync/conflict" ] ||
  fail "divergence on retry did not record conflict"
if grep -q '^newsboat ' "$LOG"; then fail "opened a conflicting cache"; fi

# A missing pending DB must not let Newsboat start over and replace the remote.
reset
printf 'SQLITE_OK baseline\n' > "$SYNC_DB"
FAIL_CP_DEST_MATCH='.push.' NEWSBOAT_APPEND='local edit' require_fail "failed push"
"$REAL_MV" "$LOCAL_DB" "$WORK/moved-local"
NEWSBOAT_APPEND='SQLITE_OK fresh' require_fail "missing pending cache"
[ "$(cat "$SYNC_DB")" = 'SQLITE_OK baseline' ] || fail "replaced remote after losing local cache"

# A command that creates no cache at all leaves nothing to reconcile.
reset
NEWSBOAT_NO_CACHE=1 require_ok "empty successful session"
printf 'SQLITE_OK initial remote\n' > "$SYNC_DB"
require_ok "first pull after empty session"
grep -q 'initial remote' "$LOCAL_DB" || fail "empty session blocked first pull"

# A timestamp-only remote refresh must not cause a pull over pending edits.
# Exercise retries with and without a previously published file.
for baseline in existing absent; do
  reset
  printf 'SQLITE_OK local\n' > "$LOCAL_DB"
  if [ "$baseline" = existing ]; then
    printf 'SQLITE_OK original remote\n' > "$SYNC_DB"
    touch -t 201901010000 "$SYNC_DB"
  fi
  FAIL_CP_DEST_MATCH='.push.' NEWSBOAT_APPEND='pending edit' require_fail "failed $baseline push"
  touch -t 202001010000 "$LOCAL_DB"
  if [ "$baseline" = existing ]; then touch "$SYNC_DB"; fi
  NEWSBOAT_APPEND='retry edit' require_ok "retry against $baseline baseline"
  grep -q 'pending edit' "$SYNC_DB" || fail "retry lost pending edit ($baseline)"
  grep -q 'retry edit' "$SYNC_DB" || fail "retry missed second edit ($baseline)"
  printf 'SQLITE_OK later remote\n' > "$SYNC_DB"
  touch -t 202001010000 "$LOCAL_DB"
  require_ok "pull after successful $baseline retry"
  grep -q 'later remote' "$LOCAL_DB" || fail "pending state survived successful push"
done

# A writer winning the final race must leave recoverable bytes, including
# when the remote did not exist at all at the start of the session.
for baseline in existing absent; do
  reset
  printf 'SQLITE_OK local\n' > "$LOCAL_DB"
  if [ "$baseline" = existing ]; then
    printf 'SQLITE_OK baseline\n' > "$SYNC_DB"
    touch -t 201901010000 "$SYNC_DB"
  fi
  RACE_PUBLICATION=1 NEWSBOAT_APPEND='local edit' run_sync
  rc=$?
  grep -q 'local edit' "$LOCAL_DB" || fail "publication race lost local edit"
  grep -rlx 'SQLITE_OK competing publication' "$HOME" > "$WORK/recovered" ||
    fail "publication race lost competing bytes ($baseline)"
  [ "$rc" -ne 0 ] || fail "publication race reported success ($baseline)"
  require_fail "publication conflict on retry ($baseline)"
  grep -qx 'SQLITE_OK competing publication' "$(cat "$WORK/recovered")" ||
    fail "retry lost competing bytes ($baseline)"
done

# SQLite must be pinned through rss.nix rather than inherited from PATH.
grep -q '"@sqlite3@"' "$RSS" || fail "rss.nix does not substitute @sqlite3@"
grep -q 'pkgs.sqlite' "$RSS" || fail "rss.nix does not use pkgs.sqlite"
grep -q '@sqlite3@' "$SOURCE" || fail "newsboat-sync.sh does not pin sqlite3"

echo 'newsboat-sync tests passed'
