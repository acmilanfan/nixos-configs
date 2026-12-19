#!/usr/bin/env bash
# Tests for hyprlock-proximity debounced, latched presence wake with a
# deterministic clock.
#
# Usage: bash nixos/home-manager/common/scripts/tests/hyprlock-proximity.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PROXIMITY="$SCRIPT_DIR/hyprlock-proximity"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hyprlock-proximity-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
STATE="$WORK/state"
LOG="$WORK/calls"
mkdir -p "$SHIM" "$STATE/iio" "$STATE/state-dir" "$WORK/run"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

export STATE WORK LOG
export XDG_RUNTIME_DIR="$WORK/run"

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf 'hyprctl %s\n' "$*" >> "$LOG"
if [ "$1" = locked ]; then
  value=$(cat "$STATE/locked" 2>/dev/null || echo false)
  if [ "$value" = __FAIL__ ]; then
    exit 1
  fi
  printf '%s\n' "$value"
  exit 0
fi
exit 1
SH

cat > "$SHIM/wtype" <<'SH'
#!/usr/bin/env bash
printf 'wtype %s\n' "$*" >> "$LOG"
exit "${TEST_WTYPE_RC:-0}"
SH

cat > "$SHIM/sleep" <<'SH'
#!/usr/bin/env bash
tick_file="$STATE/tick"
tick=$(cat "$tick_file" 2>/dev/null || echo 0)
tick=$((tick + 1))
printf '%s\n' "$tick" > "$tick_file"
now=$(cat "$STATE/now")
printf '%s\n' $((now + 100)) > "$STATE/now"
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
  rm -f "$STATE/input-idle" "$STATE/trigger" "$STATE/sleep-hook.sh" \
    "$STATE/wtype-before-recover"
  make_iio "$STATE/iio" 0 0
  : > "$LOG"
}

set_sensors() { make_iio "$STATE/iio" "$1" "$2"; }
touch_marker() { : > "$STATE/input-idle"; }
remove_marker() { rm -f "$STATE/input-idle"; }
touch_trigger() { : > "$STATE/trigger"; }
set_locked() { printf '%s\n' "$1" > "$STATE/locked"; }

write_sleep_hook() {
  cat > "$STATE/sleep-hook.sh"
  chmod +x "$STATE/sleep-hook.sh"
}

run_proximity() { # run_proximity <iterations>
  local iterations=$1
  (
    XDG_RUNTIME_DIR="$WORK/run" \
      HYPR_PRESENCE_NOW_FILE="$STATE/now" \
      HYPRLOCK_PROXIMITY_INPUT_IDLE="${HYPRLOCK_PROXIMITY_INPUT_IDLE:-$STATE/input-idle}" \
      HYPRLOCK_PROXIMITY_IIO_GLOB="${HYPRLOCK_PROXIMITY_IIO_GLOB:-$STATE/iio/iio:device*}" \
      HYPRLOCK_PROXIMITY_TRIGGER_FILE="$STATE/trigger" \
      HYPRLOCK_PROXIMITY_DEBOUNCE="${HYPRLOCK_PROXIMITY_DEBOUNCE:-0}" \
      HYPRLOCK_PROXIMITY_CLOCK_JUMP_MS="${HYPRLOCK_PROXIMITY_CLOCK_JUMP_MS:-5000}" \
      HYPRLOCK_PROXIMITY_POLL=0 \
      HYPRLOCK_PROXIMITY_MAX_ITERATIONS="$iterations" \
      PATH="$SHIM:$PATH" \
      bash "$PROXIMITY" >/dev/null 2>&1
  )
}

wtype_count() { grep -Fc 'wtype ' "$LOG" 2>/dev/null || true; }
no_wake() { [ "$1" -eq 0 ] && [ "$(wtype_count)" -eq 0 ]; }
wakes_once() { [ "$1" -eq 0 ] && [ "$(wtype_count)" -eq 1 ]; }

# --- sensorless / unlocked -------------------------------------------------
reset_state
HYPRLOCK_PROXIMITY_IIO_GLOB="$STATE/no-iio/iio:device*" run_proximity 5
rc=$?
check "no sensors exits cleanly without polling" test "$rc" -eq 0 -a ! -s "$LOG"

reset_state
set_sensors 1 0
touch_marker
run_proximity 5
rc=$?
check "unlocked present sensors never inject Return" no_wake "$rc"

# --- initial presence and normal approach ----------------------------------
reset_state
set_locked true
set_sensors 1 0
touch_marker
run_proximity 5
rc=$?
check "locked session with initial presence does not auto wake" no_wake "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 1 ]; then printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw"; fi
SH
run_proximity 4
rc=$?
check "locked absent then present wakes once" wakes_once "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  3) printf '0\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  4) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  6) printf '0\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  7) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
esac
SH
run_proximity 8
rc=$?
check "presence flicker stays latched to one attempt" wakes_once "$rc"

# --- debounce timing -------------------------------------------------------
reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  5) printf '0\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
esac
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 run_proximity 15
rc=$?
check "presence shorter than debounce does not wake" no_wake "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 1 ]; then printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw"; fi
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 run_proximity 16
rc=$?
check "sustained presence past debounce wakes once" wakes_once "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  5) printf 'x\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  6) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
esac
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 run_proximity 12
rc=$?
check "unknown reading interrupts active debounce" no_wake "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  5) printf 'x\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  6) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
esac
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 run_proximity 20
rc=$?
check "debounce restarts fully after unknown reading" wakes_once "$rc"

# --- sensor validation -----------------------------------------------------
for value in x -1 1+1 ''; do
  reset_state
  set_locked true
  set_sensors 0 0
  touch_marker
  printf '%s\n' "$value" > "$STATE/iio/iio:device0/in_proximity0_raw"
  write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 1 ]; then printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw"; fi
SH
  run_proximity 4
  rc=$?
  check "invalid reading '$value' does not arm approach" no_wake "$rc"
done

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 1 ]; then
  printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw"
  printf 'x\n' > "$STATE/iio/iio:device2/in_proximity0_raw"
fi
SH
run_proximity 4
rc=$?
check "present wins over unknown other sensor" wakes_once "$rc"

reset_state
set_locked true
touch_marker
HYPRLOCK_PROXIMITY_IIO_GLOB="$STATE/iio-missing/iio:device*" run_proximity 4
rc=$?
check "missing prox raw path while another exists is unknown" no_wake "$rc"

# --- idle marker suppression ------------------------------------------------
reset_state
set_locked true
set_sensors 0 0
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 1 ]; then printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw"; fi
SH
run_proximity 4
rc=$?
check "marker absent suppresses automatic wake" no_wake "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  4) rm -f "$STATE/input-idle" ;;
esac
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 run_proximity 15
rc=$?
check "marker removal mid-debounce cancels wake" no_wake "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  2) rm -f "$STATE/input-idle" ;;
  3) : > "$STATE/input-idle" ;;
esac
SH
run_proximity 5
rc=$?
check "marker removal during final wait cancels and disarms auto" no_wake "$rc"

# --- unlock / final recheck transitions ------------------------------------
reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  3) printf 'false\n' > "$STATE/locked" ;;
esac
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 run_proximity 15
rc=$?
check "unlock during debounce prevents injection" no_wake "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  2)
    printf 'false\n' > "$STATE/locked"
    : > "$STATE/trigger"
    ;;
esac
SH
run_proximity 4
rc=$?
check "confirmed false final recheck cancels and discards trigger" \
  test "$rc" -eq 0 -a "$(wtype_count)" -eq 0 -a ! -e "$STATE/trigger"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  3)
    printf 'false\n' > "$STATE/locked"
    : > "$STATE/trigger"
    ;;
  4)
    printf 'true\n' > "$STATE/locked"
    printf '0\n' > "$STATE/iio/iio:device0/in_proximity0_raw"
    ;;
  5) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
esac
SH
run_proximity 7
rc=$?
check "confirmed unlock resets latch and next lock wakes again" \
  test "$rc" -eq 0 -a "$(wtype_count)" -eq 2 -a ! -e "$STATE/trigger"

# --- failure and unknown-query semantics -----------------------------------
reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  3) printf '0\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  4) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
esac
SH
TEST_WTYPE_RC=1 run_proximity 6
rc=$?
check "failed wtype still consumes automatic latch" \
  test "$rc" -eq 0 -a "$(wtype_count)" -eq 1

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  2) printf 'maybe\n' > "$STATE/locked" ;;
  3)
    printf 'true\n' > "$STATE/locked"
    printf '0\n' > "$STATE/iio/iio:device0/in_proximity0_raw"
    ;;
  4) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
esac
SH
run_proximity 6
rc=$?
check "unknown lock query prevents injection and retains consumed latch" no_wake "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1)
    : > "$STATE/trigger"
    printf 'maybe\n' > "$STATE/locked"
    ;;
  2)
    grep -Fc 'wtype ' "$LOG" > "$STATE/wtype-before-recover" 2>/dev/null || echo 0 > "$STATE/wtype-before-recover"
    printf 'true\n' > "$STATE/locked"
    ;;
esac
SH
run_proximity 4
rc=$?
check "pending manual trigger survives unknown and injects after recovery" \
  test "$rc" -eq 0 -a "$(wtype_count)" -eq 1 -a "$(cat "$STATE/wtype-before-recover")" -eq 0 -a ! -e "$STATE/trigger"

# --- manual Scan Face trigger ----------------------------------------------
reset_state
set_locked true
set_sensors 0 0
touch_trigger
run_proximity 3
rc=$?
check "manual trigger works while locked without marker" test "$rc" -eq 0 -a "$(wtype_count)" -eq 1 -a ! -e "$STATE/trigger"

reset_state
set_locked false
set_sensors 1 0
touch_trigger
run_proximity 3
rc=$?
check "manual trigger is discarded while unlocked" test "$rc" -eq 0 -a "$(wtype_count)" -eq 0 -a ! -e "$STATE/trigger"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
if [ "$1" -eq 1 ]; then
  printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw"
  : > "$STATE/trigger"
fi
SH
run_proximity 4
rc=$?
check "manual and automatic request in same iteration coalesce" \
  test "$rc" -eq 0 -a "$(wtype_count)" -eq 1 -a ! -e "$STATE/trigger"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  2) : > "$STATE/trigger" ;;
esac
SH
run_proximity 4
rc=$?
check "manual request during final wait coalesces into one injection" \
  test "$rc" -eq 0 -a "$(wtype_count)" -eq 1 -a ! -e "$STATE/trigger"

# --- clock jump invalidates debounce ---------------------------------------
reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  3)
    now=$(cat "$STATE/now")
    printf '%s\n' $((now + 6000)) > "$STATE/now"
    ;;
esac
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 HYPRLOCK_PROXIMITY_CLOCK_JUMP_MS=5000 run_proximity 12
rc=$?
check "clock jump cancels active debounce" no_wake "$rc"

# --- recent input cancels armed approach across unknown states -------------
reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  3)
    rm -f "$STATE/input-idle"
    printf 'x\n' > "$STATE/iio/iio:device0/in_proximity0_raw"
    ;;
  4)
    : > "$STATE/input-idle"
    printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw"
    ;;
esac
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 run_proximity 20
rc=$?
check "marker removal during unknown sensor reading cancels armed approach" no_wake "$rc"

reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  2)
    rm -f "$STATE/input-idle"
    printf 'maybe\n' > "$STATE/locked"
    ;;
  3) : > "$STATE/input-idle" ;;
  4) printf 'true\n' > "$STATE/locked" ;;
esac
SH
HYPRLOCK_PROXIMITY_DEBOUNCE=1 run_proximity 20
rc=$?
check "marker removal during unknown lock query cancels armed approach" no_wake "$rc"

# --- clock jump invalidates decision during final wait ---------------------
reset_state
set_locked true
set_sensors 0 0
touch_marker
write_sleep_hook <<'SH'
#!/usr/bin/env bash
case "$1" in
  1) printf '1\n' > "$STATE/iio/iio:device0/in_proximity0_raw" ;;
  2)
    now=$(cat "$STATE/now")
    printf '%s\n' $((now + 6500)) > "$STATE/now"
    ;;
esac
SH
HYPRLOCK_PROXIMITY_CLOCK_JUMP_MS=5000 run_proximity 4
rc=$?
check "clock jump during final wait cancels automatic wake" no_wake "$rc"

if [ "$FAIL" -ne 0 ]; then
  echo "hyprlock-proximity tests failed"
  exit 1
fi
echo "hyprlock-proximity tests passed"
