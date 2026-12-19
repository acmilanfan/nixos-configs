#!/usr/bin/env bash
# Tests for hyprlock-absence guarded presence locking with a deterministic clock.
#
# Usage: bash nixos/home-manager/common/scripts/tests/hyprlock-absence.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ABSENCE="$SCRIPT_DIR/hyprlock-absence"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hyprlock-absence-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
STATE="$WORK/state"
LOG="$WORK/calls"
mkdir -p "$SHIM" "$STATE/iio" "$WORK/run"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

export STATE WORK LOG
export XDG_RUNTIME_DIR="$WORK/run"

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf 'hyprctl %s\n' "$*" >> "$LOG"
if [ "$1" = locked ]; then
  calls_file="$STATE/hyprctl.calls"
  calls=$(cat "$calls_file" 2>/dev/null || echo 0)
  calls=$((calls + 1))
  printf '%s\n' "$calls" > "$calls_file"
  if [ -n "${TEST_HYPRCTL_FLIP_AT:-}" ] && [ "$calls" -eq "$TEST_HYPRCTL_FLIP_AT" ]; then
    printf '%s\n' "${TEST_HYPRCTL_FLIP_OUT:-true}"
    exit 0
  fi
  value=$(cat "$STATE/locked" 2>/dev/null || echo false)
  if [ "$value" = __FAIL__ ]; then
    exit 1
  fi
  printf '%s\n' "$value"
  exit 0
fi
exit 1
SH

cat > "$SHIM/systemctl" <<'SH'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$LOG"
case "$*" in
  *is-active*hypr-idle-inhibit.service*)
    calls_file="$STATE/systemctl.calls"
    calls=$(cat "$calls_file" 2>/dev/null || echo 0)
    calls=$((calls + 1))
    printf '%s\n' "$calls" > "$calls_file"
    if [ -n "${TEST_SYSTEMCTL_HOOK_AT:-}" ] && [ "$calls" -eq "$TEST_SYSTEMCTL_HOOK_AT" ] &&
      [ -x "${TEST_SYSTEMCTL_HOOK:-}" ]; then
      bash "$TEST_SYSTEMCTL_HOOK" "$calls"
    fi
    if [ -n "${TEST_SYSTEMCTL_FLIP_AT:-}" ] && [ "$calls" -eq "$TEST_SYSTEMCTL_FLIP_AT" ]; then
      exit "${TEST_SYSTEMCTL_FLIP_RC:-0}"
    fi
    [ "$(cat "$STATE/inhibit" 2>/dev/null || echo 0)" = 1 ] && exit 0 || exit 3
    ;;
esac
exit 0
SH

cat > "$SHIM/hyprlock-session" <<'SH'
#!/usr/bin/env bash
printf 'hyprlock-session %s\n' "$*" >> "$LOG"
if [ "${1:-}" = start ]; then
  if [ "${TEST_LOCKER_START_UNLOCK:-0}" = 1 ]; then
    printf 'false\n' > "$STATE/locked"
  else
    printf 'true\n' > "$STATE/locked"
  fi
fi
SH

cat > "$SHIM/sleep" <<'SH'
#!/usr/bin/env bash
tick_file="$STATE/tick"
tick=$(cat "$tick_file" 2>/dev/null || echo 0)
tick=$((tick + 1))
printf '%s\n' "$tick" > "$tick_file"
now=$(cat "$STATE/now")
printf '%s\n' $((now + ${TEST_TICK_MS:-100})) > "$STATE/now"
if [ -x "$STATE/sleep-hook.sh" ]; then
  bash "$STATE/sleep-hook.sh" "$tick"
fi
SH
chmod +x "$SHIM"/*

export PATH="$SHIM:$PATH"

FAIL=0
check() {
  local label=$1
  shift
  if "$@"; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s\n' "$label"
    FAIL=1
  fi
}

make_iio() {
  local root=$1 d0=$2 d2=$3
  mkdir -p "$root/iio:device0" "$root/iio:device1" "$root/iio:device2"
  printf 'prox\n' > "$root/iio:device0/name"
  printf '%s\n' "$d0" > "$root/iio:device0/in_proximity0_raw"
  printf 'als\n' > "$root/iio:device1/name"
  printf '0\n' > "$root/iio:device1/in_proximity0_raw"
  printf 'prox\n' > "$root/iio:device2/name"
  printf '%s\n' "$d2" > "$root/iio:device2/in_proximity0_raw"
}

make_iio "$STATE/iio-missing" 0 0
rm -f "$STATE/iio-missing/iio:device2/in_proximity0_raw"

reset_state() {
  printf '1000000\n' > "$STATE/now"
  printf '0\n' > "$STATE/tick"
  printf 'false\n' > "$STATE/locked"
  printf '0\n' > "$STATE/inhibit"
  printf 'state: open\n' > "$STATE/lid"
  rm -f "$STATE/hyprctl.calls" "$STATE/systemctl.calls" "$STATE/input-idle" \
    "$STATE/sleep-hook.sh" "$STATE/systemctl-hook.sh" "$STATE/rc"
  make_iio "$STATE/iio" 0 0
  : > "$LOG"
}

set_sensors() { make_iio "$STATE/iio" "$1" "$2"; }
touch_marker() { : > "$STATE/input-idle"; }
remove_marker() { rm -f "$STATE/input-idle"; }
set_locked() { printf '%s\n' "$1" > "$STATE/locked"; }
set_lid() { printf 'state: %s\n' "$1" > "$STATE/lid"; }

write_sleep_hook() {
  cat > "$STATE/sleep-hook.sh"
  chmod +x "$STATE/sleep-hook.sh"
}

run_absence() { # run_absence <iterations>
  local iterations=$1
  (
    XDG_RUNTIME_DIR="$WORK/run" \
      HYPR_PRESENCE_NOW_FILE="$STATE/now" \
      HYPRLOCK_ABSENCE_INPUT_IDLE="${HYPRLOCK_ABSENCE_INPUT_IDLE:-$STATE/input-idle}" \
      HYPRLOCK_ABSENCE_IIO_GLOB="${HYPRLOCK_ABSENCE_IIO_GLOB:-$STATE/iio/iio:device*}" \
      HYPRLOCK_ABSENCE_LID_STATE="$STATE/lid" \
      HYPRLOCK_ABSENCE_DELAY="${HYPRLOCK_ABSENCE_DELAY:-0}" \
      HYPRLOCK_ABSENCE_UNLOCK_GRACE="${HYPRLOCK_ABSENCE_UNLOCK_GRACE:-0}" \
      HYPRLOCK_ABSENCE_CLOCK_JUMP_MS="${HYPRLOCK_ABSENCE_CLOCK_JUMP_MS:-5000}" \
      HYPRLOCK_ABSENCE_POLL=0 \
      HYPRLOCK_ABSENCE_MAX_ITERATIONS="$iterations" \
      PATH="$SHIM:$PATH" \
      bash "$ABSENCE" >/dev/null 2>&1
  )
}

lock_count() { grep -Fc 'hyprlock-session start' "$LOG" 2>/dev/null || true; }
no_lock() { [ "$1" -eq 0 ] && [ "$(lock_count)" -eq 0 ]; }
locks_once() { [ "$1" -eq 0 ] && [ "$(lock_count)" -eq 1 ]; }

# --- no sensors ------------------------------------------------------------
reset_state
HYPRLOCK_ABSENCE_IIO_GLOB="$STATE/no-iio/iio:device*" run_absence 5
rc=$?
check "no sensors exits cleanly without polling" test "$rc" -eq 0 -a ! -s "$LOG"

reset_state
HYPRLOCK_ABSENCE_SENSOR1="$STATE/missing-1" HYPRLOCK_ABSENCE_SENSOR2="$STATE/missing-2" \
  run_absence 5
rc=$?
check "nonexistent overrides exit cleanly without polling" test "$rc" -eq 0 -a ! -s "$LOG"

# --- discovery by name and sensor validation -------------------------------
reset_state
touch_marker
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "discovered prox sensors absent lock" locks_once "$rc"

reset_state
touch_marker
set_sensors 1 0
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "prox device0 present prevents lock (name discovery)" no_lock "$rc"

reset_state
touch_marker
HYPRLOCK_ABSENCE_IIO_GLOB="$STATE/iio-missing/iio:device*" HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "missing prox raw path is unknown and does not lock" no_lock "$rc"

for value in x -1 1+1 ''; do
  reset_state
  touch_marker
  set_sensors "$value" 0
  HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
  rc=$?
  check "invalid sensor value '$value' does not lock" no_lock "$rc"
done

reset_state
touch_marker
set_sensors 1 x
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "present sensor wins over invalid other sensor" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
chmod 000 "$STATE/iio/iio:device0/in_proximity0_raw"
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
chmod u+rw "$STATE/iio/iio:device0/in_proximity0_raw"
check "unreadable sensor is unknown and does not lock" no_lock "$rc"

# --- idle marker gating ----------------------------------------------------
reset_state
set_sensors 0 0
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "marker absent prevents lock" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 2 ]; then rm -f "$STATE/input-idle"; fi
if [ "$1" -eq 3 ]; then : > "$STATE/input-idle"; fi
SH
HYPRLOCK_ABSENCE_DELAY=1 run_absence 11
rc=$?
check "marker removal mid-countdown restarts full delay" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 2 ]; then rm -f "$STATE/input-idle"; fi
if [ "$1" -eq 3 ]; then : > "$STATE/input-idle"; fi
SH
HYPRLOCK_ABSENCE_DELAY=1 run_absence 20
rc=$?
check "marker restored mid-countdown locks after new full delay" locks_once "$rc"

# --- lid, idle inhibitor, lock state gates ---------------------------------
reset_state
touch_marker
set_sensors 0 0
set_lid closed
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "lid closed suppresses lock" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
set_lid closed
rm -f "$STATE/lid"
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "missing lid state behaves open" locks_once "$rc"

reset_state
touch_marker
set_sensors 0 0
printf '1\n' > "$STATE/inhibit"
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "manual idle inhibitor suppresses lock" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
set_locked true
HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
rc=$?
check "already locked suppresses lock" no_lock "$rc"

for value in maybe __FAIL__; do
  reset_state
  touch_marker
  set_sensors 0 0
  set_locked "$value"
  HYPRLOCK_ABSENCE_DELAY=0 run_absence 5
  rc=$?
  check "unknown lock query '$value' suppresses lock" no_lock "$rc"
done

# --- unknown/present restart full absence countdown ------------------------
for kind in present unknown; do
  reset_state
  touch_marker
  set_sensors 0 0
  if [ "$kind" = present ]; then
    val=1
  else
    val=x
  fi
  cat > "$STATE/sleep-hook.sh" <<SH
#!/usr/bin/env bash
if [ "\$1" -eq 5 ]; then printf '%s\n' '$val' > "\$STATE/iio/iio:device0/in_proximity0_raw"; fi
if [ "\$1" -eq 6 ]; then printf '0\n' > "\$STATE/iio/iio:device0/in_proximity0_raw"; fi
SH
  chmod +x "$STATE/sleep-hook.sh"
  HYPRLOCK_ABSENCE_DELAY=1 run_absence 12
  rc=$?
  check "$kind reading restarts full countdown (no early lock)" no_lock "$rc"
  reset_state
  touch_marker
  set_sensors 0 0
  cat > "$STATE/sleep-hook.sh" <<SH
#!/usr/bin/env bash
if [ "\$1" -eq 5 ]; then printf '%s\n' '$val' > "\$STATE/iio/iio:device0/in_proximity0_raw"; fi
if [ "\$1" -eq 6 ]; then printf '0\n' > "\$STATE/iio/iio:device0/in_proximity0_raw"; fi
SH
  chmod +x "$STATE/sleep-hook.sh"
  HYPRLOCK_ABSENCE_DELAY=1 run_absence 25
  rc=$?
  check "$kind reading locks after fresh full delay" locks_once "$rc"
done

# --- unlock grace ----------------------------------------------------------
reset_state
touch_marker
set_sensors 0 0
set_locked true
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 2 ]; then printf 'false\n' > "$STATE/locked"; fi
SH
HYPRLOCK_ABSENCE_DELAY=0 HYPRLOCK_ABSENCE_UNLOCK_GRACE=1 run_absence 8
rc=$?
check "unlock transition respects fresh grace" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
set_locked true
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 2 ]; then printf 'false\n' > "$STATE/locked"; fi
SH
HYPRLOCK_ABSENCE_DELAY=0 HYPRLOCK_ABSENCE_UNLOCK_GRACE=1 run_absence 20
rc=$?
check "locks after unlock grace expires" locks_once "$rc"

# --- clock jump invalidates timers -----------------------------------------
reset_state
touch_marker
set_sensors 0 0
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 4 ]; then
  now=$(cat "$STATE/now")
  printf '%s\n' $((now + 6000)) > "$STATE/now"
fi
SH
HYPRLOCK_ABSENCE_DELAY=1 HYPRLOCK_ABSENCE_UNLOCK_GRACE=1 HYPRLOCK_ABSENCE_CLOCK_JUMP_MS=5000 \
  run_absence 12
rc=$?
check "clock jump resets active countdown and unlock grace" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 4 ]; then
  now=$(cat "$STATE/now")
  printf '%s\n' $((now + 6000)) > "$STATE/now"
fi
SH
HYPRLOCK_ABSENCE_DELAY=1 HYPRLOCK_ABSENCE_UNLOCK_GRACE=1 HYPRLOCK_ABSENCE_CLOCK_JUMP_MS=5000 \
  run_absence 30
rc=$?
check "clock jump locks after fresh grace and delay" locks_once "$rc"

# --- final pre-lock rechecks -----------------------------------------------
reset_state
touch_marker
set_sensors 0 0
HYPRLOCK_ABSENCE_DELAY=1 TEST_HYPRCTL_FLIP_AT=12 TEST_HYPRCTL_FLIP_OUT=true \
  run_absence 12
rc=$?
check "final recheck cancels when lock state flips true" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
HYPRLOCK_ABSENCE_DELAY=1 HYPRLOCK_ABSENCE_UNLOCK_GRACE=2 \
  TEST_HYPRCTL_FLIP_AT=12 TEST_HYPRCTL_FLIP_OUT=true run_absence 33
rc=$?
check "confirmed lock at final recheck still grants fresh unlock grace" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
HYPRLOCK_ABSENCE_DELAY=1 HYPRLOCK_ABSENCE_UNLOCK_GRACE=2 \
  TEST_HYPRCTL_FLIP_AT=12 TEST_HYPRCTL_FLIP_OUT=true run_absence 45
rc=$?
check "confirmed lock at final recheck relocks only after grace and delay" locks_once "$rc"

reset_state
touch_marker
set_sensors 0 0
HYPRLOCK_ABSENCE_DELAY=0 HYPRLOCK_ABSENCE_UNLOCK_GRACE=2 TEST_LOCKER_START_UNLOCK=1 \
  run_absence 10
rc=$?
check "successful locker start records lock and fresh unlock grace" \
  test "$rc" -eq 0 -a "$(lock_count)" -eq 1

reset_state
touch_marker
set_sensors 0 0
cat > "$STATE/systemctl-hook.sh" <<'SH'
#!/usr/bin/env bash
now=$(cat "$STATE/now")
printf '%s\n' $((now + 6500)) > "$STATE/now"
SH
chmod +x "$STATE/systemctl-hook.sh"
HYPRLOCK_ABSENCE_DELAY=1 HYPRLOCK_ABSENCE_UNLOCK_GRACE=2 \
  HYPRLOCK_ABSENCE_CLOCK_JUMP_MS=5000 \
  TEST_SYSTEMCTL_HOOK_AT=12 TEST_SYSTEMCTL_HOOK="$STATE/systemctl-hook.sh" \
  run_absence 12
rc=$?
check "clock jump during final recheck cancels lock" no_lock "$rc"

reset_state
touch_marker
set_sensors 0 0
HYPRLOCK_ABSENCE_DELAY=1 TEST_SYSTEMCTL_FLIP_AT=12 TEST_SYSTEMCTL_FLIP_RC=0 \
  run_absence 12
rc=$?
check "final recheck cancels when idle inhibitor becomes active" no_lock "$rc"

for kind in marker lid sensor; do
  reset_state
  touch_marker
  set_sensors 0 0
  case "$kind" in
    marker) action='rm -f "$STATE/input-idle"' ;;
    lid) action='printf "state: closed\n" > "$STATE/lid"' ;;
    sensor) action='printf "1\n" > "$STATE/iio/iio:device0/in_proximity0_raw"' ;;
  esac
  cat > "$STATE/systemctl-hook.sh" <<SH
#!/usr/bin/env bash
$(printf '%s\n' "$action")
SH
  chmod +x "$STATE/systemctl-hook.sh"
  HYPRLOCK_ABSENCE_DELAY=1 TEST_SYSTEMCTL_HOOK_AT=12 TEST_SYSTEMCTL_HOOK="$STATE/systemctl-hook.sh" \
    run_absence 12
  rc=$?
  check "final recheck cancels when $kind changes" no_lock "$rc"
done

if [ "$FAIL" -ne 0 ]; then
  echo "hyprlock-absence tests failed"
  exit 1
fi
echo "hyprlock-absence tests passed"
