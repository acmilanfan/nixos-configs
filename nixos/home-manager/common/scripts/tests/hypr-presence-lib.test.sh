#!/usr/bin/env bash
# Tests for the shared Hyprland presence-sensor library.
#
# Usage: bash nixos/home-manager/common/scripts/tests/hypr-presence-lib.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LIB="$SCRIPT_DIR/hypr-presence-lib"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hypr-presence-lib-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
mkdir -p "$SHIM"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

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

if ! source "$LIB" 2>/dev/null; then
  printf 'FAIL library missing or failed to load: %s\n' "$LIB"
  exit 1
fi

make_iio() {
  local root=$1
  mkdir -p "$root/iio:device0" "$root/iio:device1" "$root/iio:device2"
  printf 'prox\n' > "$root/iio:device0/name"
  printf '1\n' > "$root/iio:device0/in_proximity0_raw"
  printf 'als\n' > "$root/iio:device1/name"
  printf '0\n' > "$root/iio:device1/in_proximity0_raw"
  printf 'prox\n' > "$root/iio:device2/name"
  printf '0\n' > "$root/iio:device2/in_proximity0_raw"
}
make_iio "$WORK/iio"

# --- discovery -------------------------------------------------------------
PROX_SENSORS=()
discover_prox_sensors "" "" "$WORK/iio/iio:device*"
rc=$?
check "discovery selects only prox devices" \
  test "$rc" -eq 0 -a "${PROX_SENSORS[*]}" = "$WORK/iio/iio:device0/in_proximity0_raw $WORK/iio/iio:device2/in_proximity0_raw"

PROX_SENSORS=()
discover_prox_sensors "" "" "$WORK/empty-iio/iio:device*"
rc=$?
check "no prox devices returns non-zero with empty sensors" \
  test "$rc" -ne 0 -a "${#PROX_SENSORS[@]}" -eq 0

printf 'als\n' > "$WORK/iio/iio:device1/name"
mkdir -p "$WORK/iio-empty"
cp -R "$WORK/iio/iio:device1" "$WORK/iio-empty/iio:device1"
PROX_SENSORS=()
discover_prox_sensors "" "" "$WORK/iio-empty/iio:device*"
rc=$?
check "only als devices returns non-zero" test "$rc" -ne 0

# missing prox raw while another prox exists is kept and yields unknown
mkdir -p "$WORK/iio-missing/iio:device0" "$WORK/iio-missing/iio:device2"
printf 'prox\n' > "$WORK/iio-missing/iio:device0/name"
printf '0\n' > "$WORK/iio-missing/iio:device0/in_proximity0_raw"
printf 'prox\n' > "$WORK/iio-missing/iio:device2/name"
PROX_SENSORS=()
discover_prox_sensors "" "" "$WORK/iio-missing/iio:device*"
rc=$?
check "missing expected prox raw path is preserved" \
  test "$rc" -eq 0 -a "${#PROX_SENSORS[@]}" -eq 2
check "missing expected prox raw path is unknown" \
  test "$(presence_state)" = unknown

# explicit overrides replace discovery
printf '1\n' > "$WORK/override-present"
printf '0\n' > "$WORK/override-zero"
PROX_SENSORS=()
discover_prox_sensors "$WORK/override-present" "" "$WORK/iio/iio:device*"
rc=$?
check "explicit override replaces discovery" \
  test "$rc" -eq 0 -a "${#PROX_SENSORS[@]}" -eq 1 -a "${PROX_SENSORS[0]}" = "$WORK/override-present"
check "explicit present override reads present" test "$(presence_state)" = present

PROX_SENSORS=()
discover_prox_sensors "$WORK/override-zero" "$WORK/missing-override" "$WORK/iio/iio:device*"
rc=$?
check "one existing and one missing override keeps both" \
  test "$rc" -eq 0 -a "${#PROX_SENSORS[@]}" -eq 2
check "one existing zero and one missing override is unknown" \
  test "$(presence_state)" = unknown

PROX_SENSORS=()
discover_prox_sensors "$WORK/no-override-1" "$WORK/no-override-2" "$WORK/iio/iio:device*"
rc=$?
check "nonexistent overrides return non-zero" test "$rc" -ne 0

# --- presence state validation --------------------------------------------
write_sensor() { printf '%s\n' "$2" > "$1"; }
write_sensor "$WORK/s1" 1
write_sensor "$WORK/s2" 0
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "1,0 is present" test "$(presence_state)" = present

write_sensor "$WORK/s1" 0
write_sensor "$WORK/s2" 0
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "0,0 is absent" test "$(presence_state)" = absent

write_sensor "$WORK/s1" 00
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "00,0 is absent" test "$(presence_state)" = absent

write_sensor "$WORK/s1" 1
write_sensor "$WORK/s2" x
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "present wins over invalid other sensor" test "$(presence_state)" = present

write_sensor "$WORK/s1" 1
write_sensor "$WORK/s2" "1+1"
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "present wins over arithmetic-like other sensor" test "$(presence_state)" = present

write_sensor "$WORK/s1" 0
write_sensor "$WORK/s2" x
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "0,x is unknown" test "$(presence_state)" = unknown

write_sensor "$WORK/s1" 0
write_sensor "$WORK/s2" -1
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "0,-1 is unknown" test "$(presence_state)" = unknown

write_sensor "$WORK/s1" 0
write_sensor "$WORK/s2" "1+1"
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "0,1+1 is unknown" test "$(presence_state)" = unknown

write_sensor "$WORK/s1" 0
write_sensor "$WORK/s2" ""
PROX_SENSORS=("$WORK/s1" "$WORK/s2")
check "0,empty is unknown" test "$(presence_state)" = unknown

write_sensor "$WORK/s1" 0
PROX_SENSORS=("$WORK/s1" "$WORK/s2-missing")
check "0,missing is unknown" test "$(presence_state)" = unknown

write_sensor "$WORK/unreadable" 0
chmod 000 "$WORK/unreadable"
PROX_SENSORS=("$WORK/s1" "$WORK/unreadable")
check "unreadable sensor is unknown" test "$(presence_state)" = unknown
chmod u+rw "$WORK/unreadable"

# --- lock_state ------------------------------------------------------------
cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf '%s' "${HYPRCTL_OUT-}"
exit "${HYPRCTL_RC:-0}"
SH
chmod +x "$SHIM/hyprctl"
export PATH="$SHIM:$PATH"

check "lock_state true" test "$(HYPRCTL_OUT=true lock_state)" = true
check "lock_state false" test "$(HYPRCTL_OUT=false lock_state)" = false
check "lock_state malformed is unknown" test "$(HYPRCTL_OUT=maybe lock_state)" = unknown
check "lock_state empty is unknown" test "$(HYPRCTL_OUT= lock_state)" = unknown
check "lock_state failing command is unknown" test "$(HYPRCTL_OUT=true HYPRCTL_RC=1 lock_state)" = unknown

# --- now_ms ----------------------------------------------------------------
printf '123456\n' > "$WORK/now-ms"
check "now_ms reads fake clock" test "$(HYPR_PRESENCE_NOW_FILE="$WORK/now-ms" now_ms)" = 123456
printf '123457\n' > "$WORK/now-ms"
check "now_ms reads advanced fake clock" test "$(HYPR_PRESENCE_NOW_FILE="$WORK/now-ms" now_ms)" = 123457
printf 'abc\n' > "$WORK/now-ms"
if HYPR_PRESENCE_NOW_FILE="$WORK/now-ms" now_ms >/dev/null 2>&1; then
  check "now_ms rejects invalid fake clock" false
else
  check "now_ms rejects invalid fake clock" true
fi

t1=$(unset HYPR_PRESENCE_NOW_FILE; now_ms)
t2=$(unset HYPR_PRESENCE_NOW_FILE; now_ms)
check "now_ms real clock is integer" bash -c '[[ "$1" =~ ^[0-9]+$ ]]' _ "$t1"
check "now_ms real clock is monotonic" test "$t2" -ge "$t1"

if [ "$FAIL" -ne 0 ]; then
  echo "hypr-presence-lib tests failed"
  exit 1
fi
echo "hypr-presence-lib tests passed"
