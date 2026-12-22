# shellcheck shell=bash
# Synced-cache wrapper for newsboat.
#
# The authoritative cache lives locally and is never touched by the cloud
# sync daemon. A portable copy lives in the synced folder and is only
# written by this script while no newsboat process has the database open,
# which makes SQLite corruption impossible.
#
# Deployed via writeShellScriptBin (shebang prepended there).
set -uo pipefail

SYNC_DB="$HOME/Nextcloud/newsboat/cache.db"
LOCAL_DB="$HOME/.local/share/newsboat/cache.db"
STAGING_DIR="$HOME/.cache/newsboat-sync"
URLS_FILE="$HOME/org/rss"

PULL_PART=""
PUSH_PART=""
cleanup() {
    if [ -n "$PULL_PART" ]; then rm -f "$PULL_PART" 2>/dev/null || true; fi
    if [ -n "$PUSH_PART" ]; then rm -f "$PUSH_PART" 2>/dev/null || true; fi
}
trap cleanup EXIT

db_is_healthy() {
    @sqlite3@ "$1" "PRAGMA integrity_check;" 2>/dev/null | grep -q '^ok$'
}

remote_fingerprint() {
    if [ -f "$SYNC_DB" ]; then
        cksum "$SYNC_DB" 2>/dev/null || printf 'unreadable\n'
    else
        printf 'absent\n'
    fi
}

if ! mkdir -p "$STAGING_DIR" "$(dirname "$LOCAL_DB")"; then
    echo "newsboat-sync: could not create local or staging directories." >&2
    exit 1
fi

# One wrapper at a time: a second one would pull over the cache under the
# first one's newsboat. The flock path is substituted in rss.nix.
exec 9>"$STAGING_DIR/lock"
if ! @flock@ -n 9; then
    echo "newsboat-sync: another newsboat-sync is running, not starting." >&2
    exit 1
fi

# A bare newsboat on the same cache holds "$LOCAL_DB.lock" with its PID.
if pid=$(cat "$LOCAL_DB.lock" 2>/dev/null) && [ -n "$pid" ] \
    && kill -0 "$pid" 2>/dev/null; then
    echo "newsboat-sync: newsboat (PID $pid) already has $LOCAL_DB open, not syncing." >&2
    exit 1
fi

REMOTE_BEFORE=$(remote_fingerprint)
PUSH_UNSAFE=0

# Pull: prefer the synced copy only if it is present and strictly newer.
if [ ! -f "$LOCAL_DB" ] || [ "$SYNC_DB" -nt "$LOCAL_DB" ]; then
    if [ -f "$SYNC_DB" ]; then
        PULL_PART="$LOCAL_DB.pull.$$"
        if ! cp "$SYNC_DB" "$PULL_PART"; then
            echo "ERROR: failed to copy the synced cache; keeping the local copy." >&2
            PUSH_UNSAFE=1
        elif [ "$(remote_fingerprint)" != "$REMOTE_BEFORE" ]; then
            echo "ERROR: synced cache changed while reading it; refusing to upload the local copy." >&2
            PUSH_UNSAFE=1
        elif ! db_is_healthy "$PULL_PART"; then
            echo "WARNING: synced cache is malformed, refusing to use it." >&2
            echo "         Continuing with the local copy at $LOCAL_DB." >&2
            echo "         Recover the synced copy from Nextcloud versions if" >&2
            echo "         the local one is not up to date." >&2
            PUSH_UNSAFE=1
        elif ! mv -f "$PULL_PART" "$LOCAL_DB"; then
            echo "ERROR: failed to install the staged local cache." >&2
            PUSH_UNSAFE=1
        else
            PULL_PART=""
            echo "newsboat-sync: pulled fresh cache from Nextcloud."
        fi
        if [ -n "$PULL_PART" ]; then
            rm -f "$PULL_PART" 2>/dev/null || true
            PULL_PART=""
        fi
    fi
fi

# Run the real newsboat (blocking). Args pass through, so "-x" still works.
# fd 9 is closed for it so browsers it spawns don't inherit the lock.
newsboat --url-file="$URLS_FILE" --cache-file="$LOCAL_DB" "$@" 9>&-
rc=$?
if [ "$PUSH_UNSAFE" = 1 ] && [ "$rc" -eq 0 ]; then
    rc=1
fi

# Push: only push a healthy local cache and never overwrite a synced copy
# that was not safely pulled or that changed while newsboat was running.
if [ ! -f "$LOCAL_DB" ]; then
    :  # newsboat ran without creating a cache (e.g. some "-x" uses); skip push
elif [ "$PUSH_UNSAFE" = 1 ]; then
    echo "ERROR: refusing to upload the local cache because the synced copy was not safely updated." >&2
    [ "$rc" -eq 0 ] && rc=1
elif db_is_healthy "$LOCAL_DB"; then
    if [ "$(remote_fingerprint)" != "$REMOTE_BEFORE" ]; then
        echo "ERROR: synced cache changed during the newsboat session; refusing to upload and overwrite it." >&2
        [ "$rc" -eq 0 ] && rc=1
    else
        PUSH_PART="$SYNC_DB.push.$$"
        push_failed=0
        if ! cp "$LOCAL_DB" "$PUSH_PART"; then
            echo "ERROR: failed to stage the local cache for upload." >&2
            push_failed=1
        elif ! db_is_healthy "$PUSH_PART"; then
            echo "ERROR: staged cache failed its integrity check; refusing to upload." >&2
            push_failed=1
        elif [ "$(remote_fingerprint)" != "$REMOTE_BEFORE" ]; then
            echo "ERROR: synced cache changed while staging the upload; refusing to overwrite it." >&2
            push_failed=1
        elif ! mv -f "$PUSH_PART" "$SYNC_DB"; then
            echo "ERROR: failed to update the synced copy of the cache." >&2
            push_failed=1
        fi
        if [ "$push_failed" = 1 ]; then
            rm -f "$PUSH_PART" 2>/dev/null || true
            PUSH_PART=""
            [ "$rc" -eq 0 ] && rc=1
        else
            PUSH_PART=""
            echo "newsboat-sync: pushed local cache to Nextcloud."
        fi
    fi
else
    echo "ERROR: local cache is malformed, refusing to overwrite the" >&2
    echo "       synced copy. Nothing was pushed. Nextcloud still holds" >&2
    echo "       the last known-good version." >&2
    [ "$rc" -eq 0 ] && rc=1
fi

exit $rc
