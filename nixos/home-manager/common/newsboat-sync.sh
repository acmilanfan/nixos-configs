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
PENDING="$LOCAL_DB.pending"
STAGING_DIR="$HOME/.cache/newsboat-sync"
CONFLICT="$STAGING_DIR/conflict"
URLS_FILE="$HOME/org/rss"
newsboat_status=0

PULL_PART=""
PUSH_PART=""
PENDING_PART=""
cleanup() {
    if [ -n "$PULL_PART" ]; then rm -f "$PULL_PART" 2>/dev/null || true; fi
    if [ -n "$PUSH_PART" ]; then rm -f "$PUSH_PART" 2>/dev/null || true; fi
    if [ -n "$PENDING_PART" ]; then rm -f "$PENDING_PART" 2>/dev/null || true; fi
}
trap cleanup EXIT

db_is_healthy() {
    [ -s "$1" ] && @sqlite3@ "$1" "PRAGMA integrity_check;" 2>/dev/null | grep -qx 'ok'
}

fingerprint() {
    if [ -L "$1" ]; then
        return 1
    elif [ -f "$1" ]; then
        @coreutils@/sha256sum < "$1"
    elif [ -e "$1" ]; then
        return 1
    else
        printf 'absent\n'
    fi
}

conflict() {
    echo "ERROR: cache sync conflict. Manual reconciliation required." >&2
    echo "Back up and reconcile $LOCAL_DB and $SYNC_DB; check $SYNC_DB.push.* for displaced copies." >&2
    echo "Then remove $PENDING and $CONFLICT if present." >&2
    # A simultaneous conflict must not mask a failed Newsboat invocation.
    if [ "$newsboat_status" -ne 0 ]; then exit "$newsboat_status"; fi
    exit 1
}

record_conflict() {
    touch "$CONFLICT" || echo "WARNING: could not record the sync conflict" >&2
    conflict
}

check_remote() {
    local current
    if ! current=$(fingerprint "$SYNC_DB") || [ "$current" != "$REMOTE_BEFORE" ]; then
        record_conflict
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
REMOTE_BEFORE=$(fingerprint "$SYNC_DB") || { echo "ERROR: cannot inspect $SYNC_DB" >&2; exit 1; }

# Pending edits take priority over timestamps, even if a sync refreshed
# the mtime of the same remote bytes. Never adopt a new baseline on retry.
if [ -e "$PENDING" ] || [ -L "$PENDING" ]; then
    if [ ! -f "$LOCAL_DB" ] || [ ! -f "$PENDING" ] || [ -L "$PENDING" ] \
        || ! baseline=$(cat "$PENDING") \
        || [ "$baseline" != "$REMOTE_BEFORE" ]; then
        record_conflict
    fi
elif [ -f "$SYNC_DB" ] && { [ ! -f "$LOCAL_DB" ] || [ "$SYNC_DB" -nt "$LOCAL_DB" ]; }; then
    # A failed pull must stop before Newsboat can make the stale copy look newer.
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
    @coreutils@/mv -fT "$PULL_PART" "$LOCAL_DB" || exit 1
    PULL_PART=""
    echo "newsboat-sync: pulled fresh cache from Nextcloud."
fi

# Persist the baseline beside the authoritative DB before Newsboat can
# write, including the first session when there may be no remote yet.
if [ ! -e "$PENDING" ]; then
    PENDING_PART=$(mktemp "$PENDING.XXXXXX") || exit 1
    printf '%s\n' "$REMOTE_BEFORE" > "$PENDING_PART" || exit 1
    @coreutils@/mv -fT "$PENDING_PART" "$PENDING" || exit 1
    PENDING_PART=""
fi

# Run the real newsboat (blocking). Args pass through, so "-x" still works.
# fd 9 is closed for it so browsers it spawns don't inherit the lock.
had_local=false
if [ -f "$LOCAL_DB" ]; then had_local=true; fi
newsboat --url-file="$URLS_FILE" --cache-file="$LOCAL_DB" "$@" 9>&-
newsboat_status=$?
if [ ! -f "$LOCAL_DB" ]; then
    # An empty first invocation (e.g. --help) had no edits to publish.
    if "$had_local"; then record_conflict; fi
    rm -f "$PENDING" || exit 1
    exit "$newsboat_status"
fi
check_remote
[ "$newsboat_status" -eq 0 ] || exit "$newsboat_status"

# Push: only push a healthy local cache and never overwrite a synced copy
# that was not safely pulled or that changed while newsboat was running.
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
if [ "$REMOTE_BEFORE" = absent ]; then
    # Create atomically without replacing a competing first publication.
    if ! @coreutils@/ln -T "$PUSH_PART" "$SYNC_DB"; then
        check_remote
        echo "ERROR: failed to create the synced copy of the cache." >&2
        exit 1
    fi
else
    # Exchange atomically so even a replacement after check_remote survives.
    # Disarm EXIT cleanup before the staging path can hold someone else's DB.
    displaced=$PUSH_PART
    PUSH_PART=""
    if ! @coreutils@/mv --exchange --no-copy -T "$displaced" "$SYNC_DB"; then
        echo "ERROR: failed to update the synced copy of the cache." >&2
        if cmp -s "$LOCAL_DB" "$displaced"; then rm -f "$displaced"; fi
        check_remote
        exit 1
    fi
    if ! previous=$(fingerprint "$displaced") || [ "$previous" != "$REMOTE_BEFORE" ]; then
        echo "Displaced Nextcloud copy retained at $displaced" >&2
        record_conflict
    fi
    rm -f "$displaced" || exit 1
fi
cmp -s "$LOCAL_DB" "$SYNC_DB" || record_conflict
rm -f "$PENDING" || exit 1
echo "newsboat-sync: pushed local cache to Nextcloud."
