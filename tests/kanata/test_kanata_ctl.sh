#!/usr/bin/env bash
# Regression tests for darwin/scripts/kanata-ctl.sh.
# Run: bash tests/kanata/test_kanata_ctl.sh
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SCRIPT="$ROOT/darwin/scripts/kanata-ctl.sh"
FIXTURE=$(mktemp -d "$HOME/ai/artifacts/nixos-configs/kanata-tests.XXXXXX" 2>/dev/null || mktemp -d)
trap 'rm -rf "$FIXTURE"' EXIT
CALLS="$FIXTURE/calls"
: > "$CALLS"

fail() {
    echo "kanata-ctl: $*" >&2
    exit 1
}

# Functions shadow external commands, so the helper can be exercised without
# root or a live launchd/HID stack.
hidutil() { printf '%s\n' "${HIDUTIL_OUTPUT:-}"; }
launchctl() {
    printf 'launchctl %s\n' "$*" >> "$CALLS"
    case "$1" in
        bootout)
            RUNNING=0
            PHASE=stop
            STOP_CHECKS=0
            ;;
        bootstrap)
            RUNNING=1
            PHASE=start
            if [ "${FAIL_BOOTSTRAP:-0}" = 1 ]; then
                RUNNING=0
                return 1
            fi
            ;;
        kickstart)
            if [ "${FAIL_KICKSTART:-0}" = 1 ]; then
                return 1
            fi
            ;;
    esac
    return 0
}
pgrep() {
    printf 'pgrep %s\n' "$*" >> "$CALLS"
    if [ "$PHASE" = stop ]; then
        STOP_CHECKS=$((STOP_CHECKS + 1))
        [ "$STOP_CHECKS" -le 2 ] || return 1
        printf '%s\n' "${PGREP_PID:-75297}"
        return 0
    fi
    [ "$RUNNING" = 1 ] || return 1
    printf '%s\n' "${PGREP_PID:-75297}"
    return 0
}
ioreg() { cat "${IOREG_FIXTURE:-/dev/null}"; }
pkill() { printf 'pkill %s\n' "$*" >> "$CALLS"; }
sleep() { printf 'sleep %s\n' "$*" >> "$CALLS"; }

RUNNING=0
PHASE=start
STOP_CHECKS=0

# shellcheck source=/dev/null
source "$SCRIPT"
KANATA_LOCK="$FIXTURE/kanata-ctl.lock"

# ensure_hid repairs a missing virtual keyboard and reports the restart.
: > "$CALLS"
HIDUTIL_OUTPUT=""
out=$(ensure_hid)
[ "$out" = restarted ] || fail "ensure_hid should report restarted (got '$out')"
grep -qx 'launchctl kickstart -k system/org.pqrs.service.daemon.Karabiner-VirtualHIDDevice-Daemon' "$CALLS" \
    || fail "ensure_hid did not kickstart the VirtualHID daemon"

# A failed kickstart must be reported as failure, not as a claimed restart.
: > "$CALLS"
HIDUTIL_OUTPUT=""
FAIL_KICKSTART=1
if out=$(ensure_hid 2> "$FIXTURE/ensure-hid.err"); then
    fail "ensure_hid should fail when launchctl kickstart fails"
fi
[ -z "$out" ] || fail "ensure_hid claimed restarted after failed kickstart (got '$out')"
grep -q 'failed to restart' "$FIXTURE/ensure-hid.err" || fail "no ensure_hid failure message"
grep -qx 'launchctl kickstart -k system/org.pqrs.service.daemon.Karabiner-VirtualHIDDevice-Daemon' "$CALLS" \
    || fail "ensure_hid did not attempt kickstart on failure path"
FAIL_KICKSTART=0

# ensure_hid is silent and does not touch the daemon when the device exists.
: > "$CALLS"
HIDUTIL_OUTPUT="Karabiner DriverKit VirtualHIDKeyboard 1.8.0"
out=$(ensure_hid)
[ -z "$out" ] || fail "ensure_hid should be quiet when present (got '$out')"
! grep -q kickstart "$CALLS" || fail "ensure_hid kickstarted despite a present device"

# health proves the input grab is really attached. A param/enumeration client
# is not enough: after a DarkWake the grab can vanish while the process and
# output sink stay alive (upstream #2094).
cat > "$FIXTURE/lib-ok.txt" <<'EOF'
    | |   +-o IOHIDLibUserClient  <class IOHIDLibUserClient, id 0x1, active>
    | |       "IOUserClientCreator" = "pid 75297, kanata-nix"
    | |       "DebugState" = {"ClientOpened"=Yes}
EOF
cat > "$FIXTURE/param-only.txt" <<'EOF'
    | |   +-o IOHIDParamUserClient  <class IOHIDParamUserClient, id 0x1, active>
    | |   |   "IOUserClientCreator" = "pid 75297, kanata-nix"
    | |   |   "DebugState" = {"ClientOpened"=Yes}
EOF
cat > "$FIXTURE/lib-other.txt" <<'EOF'
    | |   +-o IOHIDLibUserClient  <class IOHIDLibUserClient, id 0x1, active>
    | |       "IOUserClientCreator" = "pid 99999, other"
    | |       "DebugState" = {"ClientOpened"=Yes}
EOF

: > "$CALLS"
RUNNING=1
PHASE=start
IOREG_FIXTURE="$FIXTURE/lib-ok.txt"
health || fail "health should pass with a kanata-owned IOHIDLibUserClient"

: > "$CALLS"
IOREG_FIXTURE="$FIXTURE/param-only.txt"
if health 2> "$FIXTURE/health.err"; then
    fail "health should fail when only the enumeration client remains"
fi
grep -q 'input grab not present' "$FIXTURE/health.err" || fail "no health failure message"
grep -q '^sleep 0.5$' "$CALLS" || fail "health did not wait for native recovery"

: > "$CALLS"
IOREG_FIXTURE="$FIXTURE/lib-other.txt"
if health 2>/dev/null; then
    fail "health should ignore a client owned by another process"
fi

: > "$CALLS"
IOREG_FIXTURE="$FIXTURE/lib-ok.txt"
main health || fail "main health dispatch failed"

# restart stops the old instance, waits for it to release the keyboard,
# settles, and only then starts the replacement.
: > "$CALLS"
RUNNING=1
PHASE=start
STOP_CHECKS=0
restart_kanata || fail "restart_kanata failed"
grep -qx 'launchctl bootout system/local.kanata' "$CALLS" || fail "no bootout"
grep -qx 'launchctl bootstrap system /Library/LaunchDaemons/local.kanata.plist' "$CALLS" \
    || fail "no bootstrap"
! grep -q 'kickstart -k system/local.kanata' "$CALLS" || fail "restart still uses kickstart -k"

boot_line=$(grep -n '^launchctl bootout' "$CALLS" | cut -d: -f1 || true)
start_line=$(grep -n '^launchctl bootstrap' "$CALLS" | cut -d: -f1 || true)
[ "$boot_line" -lt "$start_line" ] || fail "bootstrap ran before bootout"
awk -v b="$boot_line" -v s="$start_line" \
    'NR > b && NR < s && /^sleep 1$/ { found = 1 } END { exit found ? 0 : 1 }' "$CALLS" \
    || fail "no settle delay between bootout and bootstrap"
awk -v b="$boot_line" -v s="$start_line" \
    'NR > b && NR < s && /^sleep 0.1$/ { n++ } END { exit n >= 2 ? 0 : 1 }' "$CALLS" \
    || fail "restart did not wait for the old process to exit"

# A failed start is reported, not silently ignored.
: > "$CALLS"
RUNNING=1
PHASE=start
STOP_CHECKS=0
FAIL_BOOTSTRAP=1
if restart_kanata 2> "$FIXTURE/err"; then
    fail "restart_kanata should fail when the service cannot start"
fi
grep -q 'failed to start local.kanata' "$FIXTURE/err" || fail "no failure message"
FAIL_BOOTSTRAP=0

# rescue stops kanata, repairs the HID stack, then starts it again; it must
# not rely on KeepAlive racing the daemon reset.
: > "$CALLS"
RUNNING=1
PHASE=start
STOP_CHECKS=0
neutralize() { printf 'neutralize\n' >> "$CALLS"; }
reset_hid() { printf 'reset-hid\n' >> "$CALLS"; }
main rescue || fail "rescue failed"
grep -qx neutralize "$CALLS" || fail "rescue did not neutralize"
grep -qx reset-hid "$CALLS" || fail "rescue did not reset the HID stack"
neutral_line=$(grep -n '^neutralize$' "$CALLS" | cut -d: -f1 || true)
boot_line=$(grep -n '^launchctl bootout' "$CALLS" | cut -d: -f1 || true)
reset_line=$(grep -n '^reset-hid$' "$CALLS" | cut -d: -f1 || true)
start_line=$(grep -n '^launchctl bootstrap' "$CALLS" | cut -d: -f1 || true)
[ "$neutral_line" -lt "$boot_line" ] && [ "$boot_line" -lt "$reset_line" ] \
    && [ "$reset_line" -lt "$start_line" ] \
    || fail "rescue ran in the wrong order"

# kill SIGKILLs a hung kanata first, then restarts it in order instead of
# leaving the respawn to KeepAlive.
: > "$CALLS"
RUNNING=1
PHASE=start
STOP_CHECKS=0
main kill || fail "kill failed"
kill_line=$(grep -n '^pkill -9 -x kanata-nix$' "$CALLS" | cut -d: -f1 || true)
boot_line=$(grep -n '^launchctl bootout' "$CALLS" | cut -d: -f1 || true)
start_line=$(grep -n '^launchctl bootstrap' "$CALLS" | cut -d: -f1 || true)
[ -n "$kill_line" ] && [ -n "$boot_line" ] && [ -n "$start_line" ] \
    || fail "kill did not SIGKILL and restart kanata"
[ "$kill_line" -lt "$boot_line" ] && [ "$boot_line" -lt "$start_line" ] \
    || fail "kill ran in the wrong order"

# Restarts are serialised: while another live process holds the lock, a
# restart waits and finally gives up without touching the daemon.
: > "$CALLS"
RUNNING=1
PHASE=start
STOP_CHECKS=0
/bin/sleep 30 &
holder=$!
mkdir "$KANATA_LOCK" && echo "$holder" > "$KANATA_LOCK/pid"
if main restart 2> "$FIXTURE/err"; then
    fail "restart ran while another restart held the lock"
fi
grep -q 'another restart is still running' "$FIXTURE/err" || fail "no lock-wait message"
! grep -q '^launchctl' "$CALLS" || fail "restart touched the daemon without the lock"
[ "$(grep -c '^sleep 0.1$' "$CALLS")" -ge 100 ] || fail "restart did not wait for the lock"
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null || true

# A lock left by a dead process is taken over, and released afterwards.
: > "$CALLS"
RUNNING=1
PHASE=start
STOP_CHECKS=0
main restart || fail "restart did not take over a stale lock"
grep -qx 'launchctl bootstrap system /Library/LaunchDaemons/local.kanata.plist' "$CALLS" \
    || fail "restart with a stale lock did not start kanata"
[ ! -e "$KANATA_LOCK" ] || fail "lock not released after restart"

# Both automatic callers see the same broken process. Block the first
# bootout until the other caller actually waits on the real directory lock.
overlap() (
    local first=$1 second=$2
    : > "$CALLS"
    rm -f "$FIXTURE/stopping" "$FIXTURE/waiting"
    echo 111 > "$FIXTURE/pid"
    await_file() {
        local i
        for ((i=0; i<200; i++)); do
            [ -e "$1" ] && return 0
            /bin/sleep 0.01
        done
        return 1
    }
    pgrep() { cat "$FIXTURE/pid" 2>/dev/null; }
    ioreg() {
        [ -d "$KANATA_LOCK" ] || return 1
        cat "$FIXTURE/lib-ok.txt"
    }
    sleep() {
        if [ "$1" = 0.1 ]; then
            touch "$FIXTURE/waiting"
            /bin/sleep 0.01
        fi
    }
    launchctl() {
        echo "$1" >> "$CALLS"
        case "$1" in
            bootout)
                touch "$FIXTURE/stopping"
                await_file "$FIXTURE/waiting" || exit 1
                rm -f "$FIXTURE/pid" ;;
            bootstrap) echo 75297 > "$FIXTURE/pid" ;;
        esac
    }
    main "$first" &
    local worker=$!
    await_file "$FIXTURE/stopping" || fail "$first did not start recovery"
    main "$second" || fail "$second failed while waiting for $first"
    wait "$worker" || fail "$first failed"
    [ "$(grep -cx bootout "$CALLS")" = 1 ] || fail "$first + $second stopped twice"
    [ "$(grep -cx bootstrap "$CALLS")" = 1 ] || fail "$first + $second started twice"
)
overlap restart-if-needed restart-regrab
overlap restart-regrab restart-if-needed

# A genuinely missing process still needs to be brought back.
: > "$CALLS"
RUNNING=0
main restart-if-needed || fail "missing process was not restarted"
grep -q '^launchctl bootstrap' "$CALLS" || fail "missing process was skipped"

# Native recovery can repair the grab before a queued wake check runs. A
# fresh re-grab on that same PID still needs to clear held keys (#2224).
: > "$CALLS"
IOREG_FIXTURE="$FIXTURE/lib-ok.txt"
main restart-if-needed || fail "healthy wake check failed"
! grep -q '^launchctl' "$CALLS" || fail "healthy wake restarted"
main restart-regrab || fail "fresh re-grab failed"
main restart || fail "forced restart failed"
[ "$(grep -c '^launchctl bootstrap' "$CALLS")" = 2 ] || fail "re-grab or force was skipped"

# The installed entrypoint still dispatches (and does not run from a source).
if bash "$SCRIPT" > /dev/null 2> "$FIXTURE/usage"; then
    fail "kanata-ctl without arguments should exit non-zero"
fi
grep -q usage "$FIXTURE/usage" || fail "kanata-ctl without arguments should print usage"

echo "kanata-ctl: all cases passed"
