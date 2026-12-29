#!/usr/bin/env bash
# Regression tests for the hyprlock session helpers.
#
# A leaked hyprlock process used to:
#   - make hyprlock-proximity inject Return every 10 s into the focused app
#   - make hyprlock-absence believe the session was locked, disabling absence lock
#
# Both services must key off Hyprland's real session-lock state
# (`hyprctl locked`), never off process existence.
#
# hyprctl, hyprlock, wtype, systemctl and hyprlock-session are stubs. The
# process name used for stale-locker tests is unique per run, so a real
# hyprlock or a concurrent suite is never touched.
#
# Usage: bash nixos/home-manager/common/scripts/tests/hyprlock-session.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hyprlock-session-test.XXXXXX")" && pwd -P)
cleanup() {
  if [ -n "${WATCH_PID:-}" ]; then
    kill "$WATCH_PID" 2>/dev/null || true
    wait "$WATCH_PID" 2>/dev/null || true
  fi
  reap_stale
  rm -rf "$WORK"
}
trap cleanup EXIT

SHIM="$WORK/shim"
STATE="$WORK/state"
LOG="$WORK/calls"
RUN="$WORK/run"
mkdir -p "$SHIM" "$STATE" "$RUN"

export XDG_RUNTIME_DIR="$RUN"
export STATE LOG
export HYPRLAND_INSTANCE_SIGNATURE=test-sig
export HYPRLOCK_BIN="$SHIM/hyprlock"
PROC="hl$$"
export HYPRLOCK_PROCESS_NAME="$PROC"
printf 'state: open\n' > "$STATE/lid-open"
export HYPRLOCK_ABSENCE_LID_STATE="$STATE/lid-open"
export HYPRLOCK_ABSENCE_IIO_GLOB="$STATE/no-iio/iio:device*"
export HYPRLOCK_PROXIMITY_IIO_GLOB="$STATE/no-iio/iio:device*"
export HYPRLOCK_ABSENCE_INPUT_IDLE="$STATE/input-idle"
export HYPRLOCK_ABSENCE_UNLOCK_GRACE=0
export HYPRLOCK_PROXIMITY_INPUT_IDLE="$STATE/input-idle"
export HYPRLOCK_PROXIMITY_DEBOUNCE=0
export PATH="$SHIM:$PATH"

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  locked)
    [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || { echo "no signature" >&2; exit 1; }
    if [ -n "${BAD_QUERY:-}" ]; then
      echo query >> "$STATE/queries"
      if [ "$(wc -l < "$STATE/queries")" -ge "${BAD_FROM:-2}" ]; then
        case "$BAD_QUERY" in
          unknown) echo unknown ;;
          error) exit 1 ;;
          *) echo "$BAD_QUERY"; exit 1 ;;
        esac
        exit 0
      fi
    fi
    cat "$STATE/locked"
    ;;
  instances)
    printf 'instance test-sig:\n\ttime: 1\n\tpid: 1\n\twl socket: wayland-test\n\n'
    ;;
  *)
    echo "unexpected hyprctl: $*" >&2
    exit 1
    ;;
esac
SH

cat > "$SHIM/hyprlock" <<'SH'
#!/usr/bin/env bash
printf 'hyprlock\n' >> "$LOG"
if [ -n "${HYPRLOCK_STUB_STARTED:-}" ]; then
  touch "$HYPRLOCK_STUB_STARTED"
fi
sleep "${HYPRLOCK_STUB_DELAY:-0.05}"
printf 'true\n' > "$STATE/locked"
if [ -n "${HYPRLOCK_STUB_DONE:-}" ]; then
  touch "$HYPRLOCK_STUB_DONE"
fi
SH

cat > "$SHIM/wtype" <<'SH'
#!/usr/bin/env bash
printf 'wtype %s\n' "$*" >> "$LOG"
SH

cat > "$SHIM/systemctl" <<'SH'
#!/usr/bin/env bash
# hypr-idle-inhibit.service is inactive in tests
exit 1
SH

cat > "$SHIM/hyprlock-session" <<'SH'
#!/usr/bin/env bash
printf 'hyprlock-session %s\n' "$*" >> "$LOG"
printf 'true\n' > "$STATE/locked"
SH
chmod +x "$SHIM"/*

pass=0
fail=0
ok() {
  printf 'PASS  %s\n' "$1"
  pass=$((pass + 1))
}
no() {
  printf 'FAIL  %s\n' "$1"
  [ -s "$LOG" ] && printf '      calls: %s\n' "$(tr '\n' ';' < "$LOG")"
  fail=$((fail + 1))
}

reset_state() {
  : > "$LOG"
  printf 'false\n' > "$STATE/locked"
  printf '0\n' > "$STATE/sensor1"
  printf '0\n' > "$STATE/sensor2"
  : > "$STATE/input-idle"
  rm -f "$STATE/trigger"
}

set_locked() { printf '%s\n' "$1" > "$STATE/locked"; }
count_log() { grep -c -- "$1" "$LOG" 2>/dev/null || true; }

start_stale() {
  # A bash symlink with the unique process name gives it that comm name, so
  # pgrep and pkill see it like the real hyprlock binary.
  ln -sf "$(command -v bash)" "$WORK/$PROC"
  "$WORK/$PROC" -c 'if [ "$1" = stubborn ]; then trap "" TERM; fi; while :; do sleep 1; done' _ "${1:-normal}" &
  STALE_PID=$!
  for _ in $(seq 1 20); do
    pgrep -x "$PROC" >/dev/null && return 0
    sleep 0.05
  done
  return 1
}

reap_stale() {
  [ -n "${STALE_PID:-}" ] || return 0
  kill -KILL "$STALE_PID" 2>/dev/null || true
  wait "$STALE_PID" 2>/dev/null || true
  unset STALE_PID
}

run_proximity() { # run_proximity <iterations>
  HYPRLOCK_PROXIMITY_SENSOR1="$STATE/sensor1" \
    HYPRLOCK_PROXIMITY_SENSOR2="$STATE/sensor2" \
    HYPRLOCK_PROXIMITY_TRIGGER_FILE="$STATE/trigger" \
    HYPRLOCK_PROXIMITY_POLL=0 \
    HYPRLOCK_PROXIMITY_MAX_ITERATIONS="$1" \
    "$SCRIPT_DIR/hyprlock-proximity"
}

run_absence() { # run_absence <delay> <iterations>
  HYPRLOCK_ABSENCE_SENSOR1="$STATE/sensor1" \
    HYPRLOCK_ABSENCE_SENSOR2="$STATE/sensor2" \
    HYPRLOCK_ABSENCE_DELAY="$1" \
    HYPRLOCK_ABSENCE_POLL=0.1 \
    HYPRLOCK_ABSENCE_MAX_ITERATIONS="$2" \
    "$SCRIPT_DIR/hyprlock-absence"
}

echo "== hyprlock-session =="

for bad in unknown error true false; do
  reset_state
  : > "$STATE/queries"
  set_locked true
  if start_stale &&
     ! BAD_QUERY=$bad HYPRLOCK_START_TIMEOUT=1 "$SCRIPT_DIR/hyprlock-session" start &&
     [ "$(wc -l < "$STATE/queries")" -ge 2 ] && kill -0 "$STALE_PID" && [ ! -s "$LOG" ]; then
    ok "inconclusive second query ($bad) preserves live locker and fails start"
  else
    no "inconclusive second query ($bad) preserves live locker and fails start"
  fi
  reap_stale
done
reset_state
: > "$STATE/queries"
if ! BAD_QUERY=true BAD_FROM=3 HYPRLOCK_START_TIMEOUT=1 "$SCRIPT_DIR/hyprlock-session" start &&
   grep -qx hyprlock "$LOG"; then
  ok "failed query printing true cannot confirm a new locker"
else
  no "failed query printing true cannot confirm a new locker"
fi

reset_state
if start_stale stubborn &&
   HYPRLOCK_STALE_STEPS=3 timeout --kill-after=0.2s 1.5s "$SCRIPT_DIR/hyprlock-session" start &&
   [ "$(cat "$STATE/locked")" = true ] && [ "$(count_log '^hyprlock$')" -eq 1 ]; then
  ok "TERM-resistant stale locker replaced within the suspend budget"
else
  no "TERM-resistant stale locker replaced within the suspend budget"
fi
reap_stale

reset_state
set_locked true
if "$SCRIPT_DIR/hyprlock-session" start && [ ! -s "$LOG" ]; then
  ok "start does nothing when the compositor reports the session locked"
else
  no "start does nothing when the compositor reports the session locked"
fi

reset_state
if "$SCRIPT_DIR/hyprlock-session" start && grep -qx 'hyprlock' "$LOG" && [ "$(cat "$STATE/locked")" = true ]; then
  ok "start launches hyprlock when unlocked and waits for the lock"
else
  no "start launches hyprlock when unlocked and waits for the lock"
fi

reset_state
if start_stale; then
  "$SCRIPT_DIR/hyprlock-session" start
  rc=$?
  reap_stale
  if [ "$rc" -eq 0 ] && ! pgrep -x "$PROC" >/dev/null && [ "$(count_log '^hyprlock$')" -eq 1 ]; then
    ok "start reaps a stale hyprlock when the session is unlocked"
  else
    no "start reaps a stale hyprlock when the session is unlocked"
  fi
else
  no "start reaps a stale hyprlock when the session is unlocked (could not start fixture)"
fi

reset_state
set_locked true
if start_stale; then
  (sleep 0.2; set_locked false) &
  WATCH_PID=$!
  "$SCRIPT_DIR/hyprlock-session" restart
  rc=$?
  kill "$WATCH_PID" 2>/dev/null || true
  wait "$WATCH_PID" 2>/dev/null || true
  unset WATCH_PID
  reap_stale
  if [ "$rc" -eq 0 ] && [ "$(count_log '^hyprlock$')" -eq 1 ] && [ "$(cat "$STATE/locked")" = true ]; then
    ok "restart replaces a wedged locked instance"
  else
    no "restart replaces a wedged locked instance"
  fi
else
  no "restart replaces a wedged locked instance (could not start fixture)"
fi

reset_state
if (
  unset HYPRLAND_INSTANCE_SIGNATURE
  "$SCRIPT_DIR/hyprlock-session" start
); then
  if grep -qx 'hyprlock' "$LOG"; then
    ok "start works from a TTY without a Hyprland environment"
  else
    no "start works from a TTY without a Hyprland environment"
  fi
else
  no "start works from a TTY without a Hyprland environment"
fi
export HYPRLAND_INSTANCE_SIGNATURE=test-sig

reset_state
if start_stale; then
  # An outer timeout models hypr-sleep-prepare's bounded waiter expiring while
  # the locker is still starting; the detached locker must survive.
  outer_rc=0
  HYPRLOCK_STUB_DELAY=1.2 HYPRLOCK_STUB_STARTED="$STATE/locker-started" \
    HYPRLOCK_STUB_DONE="$STATE/locker-done" HYPRLOCK_START_TIMEOUT=5 \
    timeout --kill-after=0.1s 0.6s "$SCRIPT_DIR/hyprlock-session" start >/dev/null 2>&1 || outer_rc=$?
  for _ in $(seq 1 150); do
    [ -e "$STATE/locker-done" ] && break
    sleep 0.02
  done
  if [ "$outer_rc" -ne 0 ] && [ -e "$STATE/locker-started" ] &&
    [ -e "$STATE/locker-done" ] && [ "$(cat "$STATE/locked")" = true ] &&
    ! pgrep -x "$PROC" >/dev/null; then
    ok "timed-out waiter still reaps stale locker and detaches slow locker"
  else
    no "timed-out waiter still reaps stale locker and detaches slow locker"
  fi
  reap_stale
else
  no "timed-out waiter still reaps stale locker and detaches slow locker (could not start fixture)"
fi

echo "== hyprlock-proximity =="

reset_state
printf '1\n' > "$STATE/sensor1"
start_stale
rc=0
run_proximity 5 || rc=$?
reap_stale
if [ "$rc" -eq 0 ] && [ "$(count_log '^wtype ')" -eq 0 ]; then
  ok "unlocked session never injects Return, even with a leaked process"
else
  no "unlocked session never injects Return, even with a leaked process"
fi

reset_state
set_locked true
printf '1\n' > "$STATE/sensor1"
rc=0
run_proximity 10 || rc=$?
if [ "$rc" -eq 0 ] && [ "$(count_log '^wtype ')" -eq 0 ]; then
  ok "locked session with initial presence does not auto-wake"
else
  no "locked session with initial presence does not auto-wake"
fi

reset_state
set_locked true
touch "$STATE/trigger"
rc=0
run_proximity 3 || rc=$?
if [ "$rc" -eq 0 ] && [ "$(count_log '^wtype ')" -eq 1 ] && [ ! -e "$STATE/trigger" ]; then
  ok "manual scan-face trigger wakes while locked"
else
  no "manual scan-face trigger wakes while locked"
fi

reset_state
touch "$STATE/trigger"
rc=0
run_proximity 3 || rc=$?
if [ "$rc" -eq 0 ] && [ "$(count_log '^wtype ')" -eq 0 ] && [ ! -e "$STATE/trigger" ]; then
  ok "manual scan-face trigger is discarded while unlocked"
else
  no "manual scan-face trigger is discarded while unlocked"
fi

echo "== hyprlock-absence =="

reset_state
set_locked true
rc=0
run_absence 0 5 || rc=$?
if [ "$rc" -eq 0 ] && [ "$(count_log '^hyprlock-session ')" -eq 0 ]; then
  ok "absence lock does nothing when the compositor reports locked"
else
  no "absence lock does nothing when the compositor reports locked"
fi

reset_state
rc=0
run_absence 1 30 || rc=$?
if [ "$rc" -eq 0 ] && [ "$(count_log '^hyprlock-session start')" -eq 1 ]; then
  ok "absence lock starts the locker after the delay"
else
  no "absence lock starts the locker after the delay"
fi

reset_state
start_stale
rc=0
run_absence 0 5 || rc=$?
reap_stale
if [ "$rc" -eq 0 ] && [ "$(count_log '^hyprlock-session start')" -eq 1 ]; then
  ok "a leaked process does not suppress absence lock"
else
  no "a leaked process does not suppress absence lock"
fi

reset_state
printf '1\n' > "$STATE/sensor1"
rc=0
run_absence 0 5 || rc=$?
if [ "$rc" -eq 0 ] && [ "$(count_log '^hyprlock-session ')" -eq 0 ]; then
  ok "presence prevents absence lock"
else
  no "presence prevents absence lock"
fi

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
