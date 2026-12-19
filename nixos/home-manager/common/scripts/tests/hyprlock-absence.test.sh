#!/usr/bin/env bash
# Tests for hyprlock-absence lid and idle-inhibitor gating.
#
# Usage: bash nixos/home-manager/common/scripts/tests/hyprlock-absence.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ABSENCE="$SCRIPT_DIR/hyprlock-absence"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hyprlock-absence-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
LOG="$WORK/calls"
mkdir -p "$SHIM"
trap 'rm -rf "$WORK"' EXIT

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf 'hyprctl %s\n' "$*" >> "$LOG"
case "${1:-}" in
  locked) echo "${HYPRCTL_LOCKED:-false}" ;;
  *) exit 1 ;;
esac
SH

cat > "$SHIM/systemctl" <<'SH'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$LOG"
case "$*" in
  *is-active*hypr-idle-inhibit.service*)
    [ "${HYPRCTL_INHIBIT_ACTIVE:-0}" = 1 ] && exit 0 || exit 3
    ;;
esac
exit 0
SH

cat > "$SHIM/hyprlock-session" <<'SH'
#!/usr/bin/env bash
printf 'hyprlock-session %s\n' "$*" >> "$LOG"
SH
chmod +x "$SHIM"/*

export PATH="$SHIM:$PATH"
export LOG
export HYPRLOCK_ABSENCE_SENSOR1="$WORK/sensor-1"
export HYPRLOCK_ABSENCE_SENSOR2="$WORK/sensor-2"
export HYPRLOCK_ABSENCE_DELAY=0
export HYPRLOCK_ABSENCE_POLL=0.01
export HYPRLOCK_ABSENCE_MAX_ITERATIONS=2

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

set_sensors() {
  printf '%s\n' "$1" > "$HYPRLOCK_ABSENCE_SENSOR1"
  printf '%s\n' "$2" > "$HYPRLOCK_ABSENCE_SENSOR2"
}

set_lid() {
  local path=$1 value=$2
  printf 'state: %s\n' "$value" > "$path"
}

# --- no sensors: exit cleanly without polling ------------------------------
rm -f "$HYPRLOCK_ABSENCE_SENSOR1" "$HYPRLOCK_ABSENCE_SENSOR2"
: > "$LOG"
bash "$ABSENCE" >/dev/null 2>&1
check "no sensors exits cleanly" [ ! -s "$LOG" ]

# --- lid closed: sensors are meaningless, never lock -----------------------
set_sensors 0 0
set_lid "$WORK/lid-closed" closed
: > "$LOG"
HYPRLOCK_ABSENCE_LID_STATE="$WORK/lid-closed" bash "$ABSENCE" >/dev/null 2>&1
check "lid closed skips absence lock" bash -c "! grep -Fq 'hyprlock-session start' '$LOG'"
check "lid closed still polls locked state" grep -Fq 'hyprctl locked' "$LOG"

# --- lid open: absence still locks ----------------------------------------
set_lid "$WORK/lid-open" open
: > "$LOG"
HYPRLOCK_ABSENCE_LID_STATE="$WORK/lid-open" bash "$ABSENCE" >/dev/null 2>&1
check "lid open locks on absence" grep -Fq 'hyprlock-session start' "$LOG"

# --- missing lid path behaves like open -----------------------------------
: > "$LOG"
HYPRLOCK_ABSENCE_LID_STATE="$WORK/no-such-lid" bash "$ABSENCE" >/dev/null 2>&1
check "missing lid state locks on absence" grep -Fq 'hyprlock-session start' "$LOG"

# --- manual idle inhibitor still wins -------------------------------------
: > "$LOG"
HYPRLOCK_ABSENCE_LID_STATE="$WORK/lid-open" HYPRCTL_INHIBIT_ACTIVE=1 \
  bash "$ABSENCE" >/dev/null 2>&1
check "manual idle inhibitor suppresses absence lock" bash -c "! grep -Fq 'hyprlock-session start' '$LOG'"

# --- already locked does not start another locker --------------------------
: > "$LOG"
HYPRLOCK_ABSENCE_LID_STATE="$WORK/lid-open" HYPRCTL_LOCKED=true \
  bash "$ABSENCE" >/dev/null 2>&1
check "already locked does not start hyprlock" bash -c "! grep -Fq 'hyprlock-session start' '$LOG'"

if [ "$FAIL" -ne 0 ]; then
  echo "hyprlock-absence tests failed"
  exit 1
fi
echo "hyprlock-absence tests passed"
