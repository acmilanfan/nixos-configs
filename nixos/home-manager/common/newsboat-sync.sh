# shellcheck shell=bash
# Synced-cache wrapper for newsboat.
#
# The authoritative cache lives locally and is never touched by the cloud
# sync daemon. A portable copy lives in the synced folder and is only
# written by this script after Newsboat exits. Always stage a copy before
# publishing it and stop on conflicting local and Nextcloud changes.
#
# Deployed via writeShellScriptBin (shebang prepended there).
set -uo pipefail

SYNC_DB="$HOME/Nextcloud/newsboat/cache.db"
LOCAL_DB="$HOME/.local/share/newsboat/cache.db"
STAGING_DIR="$HOME/.cache/newsboat-sync"
CONFLICT="$STAGING_DIR/conflict"
URLS_FILE="$HOME/org/rss"

PULL_PART=""
PUSH_PART=""
cleanup() {
    if [ -n "$PULL_PART" ]; then rm -f "$PULL_PART" 2>/dev/null || true; fi
    if [ -n "$PUSH_PART" ]; then rm -f "$PUSH_PART" 2>/dev/null || true; fi
}
trap cleanup EXIT

db_is_healthy() {
    [ -s "$1" ] && @sqlite3@ "$1" "PRAGMA integrity_check;" 2>/dev/null | grep -qx 'ok'
}

remote_fingerprint() {
    if [ -L "$SYNC_DB" ]; then
        return 1
    elif [ -f "$SYNC_DB" ]; then
        cksum "$SYNC_DB"
    elif [ -e "$SYNC_DB" ]; then
        return 1
    else
        printf 'absent\n'
    fi
}

conflict() {
    echo "ERROR: synced cache changed during this session. Refusing to overwrite either copy." >&2
    echo "Back up and reconcile $LOCAL_DB and $SYNC_DB, then remove $CONFLICT." >&2
    exit 1
}

check_remote() {
    local current
    if ! current=$(remote_fingerprint) || [ "$current" != "$REMOTE_BEFORE" ]; then
        touch "$CONFLICT" || echo "WARNING: could not record the sync conflict" >&2
        conflict
    fi
}

if ! mkdir -p "$STAGING_DIR" "$(dirname "$LOCAL_DB")"; then
    echo "newsboat-sync: could not create local or staging directories." >&2
    exit 1
fi

# One wrapper at a time: a second one would pull over the cache under the
# first one's newsboat. The flock path is substituted in rss.nix.
exec 9>"$STAGING_DIR/lock" || exit 1
if ! @flock@ -n 9; then
    echo "newsboat-sync: another newsboat-sync is running, not starting." >&2
    exit 1
fi

# A bare Newsboat does not take the wrapper lock. Check its PID file again
# after staging so a new reader cannot go unnoticed for a whole copy.
check_local_idle() {
    local pid
    if pid=$(cat "$LOCAL_DB.lock" 2>/dev/null) && [[ "$pid" =~ ^[1-9][0-9]*$ ]] \
        && kill -0 "$pid" 2>/dev/null; then
        echo "newsboat-sync: newsboat (PID $pid) already has $LOCAL_DB open, not syncing." >&2
        exit 1
    fi
}
check_local_idle

[ ! -e "$CONFLICT" ] || conflict
REMOTE_BEFORE=$(remote_fingerprint) || { echo "ERROR: cannot inspect $SYNC_DB" >&2; exit 1; }

# Pull: prefer the synced copy only if it is present and strictly newer.
# A failed pull must stop before Newsboat can make the stale copy look newer.
if [ -f "$SYNC_DB" ] && { [ ! -f "$LOCAL_DB" ] || [ "$SYNC_DB" -nt "$LOCAL_DB" ]; }; then
    PULL_PART=$(mktemp "$LOCAL_DB.pull.XXXXXX") || exit 1
    if ! cp "$SYNC_DB" "$PULL_PART"; then
        echo "ERROR: failed to copy the synced cache; keeping the local copy." >&2
        exit 1
    fi
    if ! db_is_healthy "$PULL_PART"; then
        echo "ERROR: synced cache is malformed. Check Nextcloud versions before retrying." >&2
        exit 1
    fi
    check_remote
    check_local_idle
    mv -f "$PULL_PART" "$LOCAL_DB" || exit 1
    PULL_PART=""
    echo "newsboat-sync: pulled fresh cache from Nextcloud."
fi

# Run the real newsboat (blocking). Args pass through, so "-x" still works.
# fd 9 is closed for it so browsers it spawns don't inherit the lock.
newsboat --url-file="$URLS_FILE" --cache-file="$LOCAL_DB" "$@" 9>&-
rc=$?
check_remote
[ "$rc" -eq 0 ] || exit "$rc"

# Push: only push a healthy local cache and never overwrite a synced copy
# that was not safely pulled or that changed while newsboat was running.
[ -f "$LOCAL_DB" ] || exit 0
check_local_idle
PUSH_PART=$(mktemp "$SYNC_DB.push.XXXXXX") || exit 1
if ! cp "$LOCAL_DB" "$PUSH_PART"; then
    echo "ERROR: failed to stage the local cache for upload." >&2
    exit 1
fi
if ! db_is_healthy "$PUSH_PART"; then
    echo "ERROR: staged local cache is malformed, refusing to upload." >&2
    exit 1
fi
if ! cmp -s "$LOCAL_DB" "$PUSH_PART"; then
    echo "ERROR: local cache changed while staging it; refusing to upload." >&2
    exit 1
fi
check_local_idle
check_remote
if ! mv -f "$PUSH_PART" "$SYNC_DB"; then
    echo "ERROR: failed to update the synced copy of the cache." >&2
    exit 1
fi
PUSH_PART=""
echo "newsboat-sync: pushed local cache to Nextcloud."
