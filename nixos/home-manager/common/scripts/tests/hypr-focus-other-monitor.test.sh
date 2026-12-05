#!/usr/bin/env bash
# Tests for hypr-focus-other-monitor: focus by monitor name, cycling.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FOCUS="$SCRIPT_DIR/hypr-focus-other-monitor"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hypr-focus-other-monitor-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
STATE="$WORK/state"
LOG="$WORK/calls"
mkdir -p "$SHIM" "$STATE"

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

export PATH="$SHIM:$PATH"
export STATE LOG

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf 'hyprctl %s\n' "$*" >> "$LOG"
case "${1:-}" in
  activeworkspace) cat "$STATE/active.json" ;;
  monitors) cat "$STATE/monitors.json" ;;
  eval) printf 'eval %s\n' "${2:-}" ;;
  dispatch) printf 'dispatch %s\n' "${2:-}" ;;
esac
SH
chmod +x "$SHIM/hyprctl"

FAIL=0
check_contains() {
  local label=$1 needle=$2
  if grep -Fq -- "$needle" "$LOG"; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s (missing: %s)\n' "$label" "$needle"
    FAIL=1
  fi
}

check_not_contains() {
  local label=$1 needle=$2
  if grep -Fq -- "$needle" "$LOG"; then
    printf 'FAIL %s (unexpected: %s)\n' "$label" "$needle"
    FAIL=1
  else
    printf 'PASS %s\n' "$label"
  fi
}

set_monitors() {
  local names=$1 current=$2 json='[' sep=''
  local name id=0
  for name in $names; do
    json+="$sep{\"id\":$id,\"name\":\"$name\"}"
    sep=','
    id=$((id + 1))
  done
  json+=']'
  printf '%s\n' "$json" > "$STATE/monitors.json"
  printf '{"monitor":"%s","monitorID":0}\n' "$current" > "$STATE/active.json"
}

run_focus() {
  : > "$LOG"
  "$FOCUS"
}

set_monitors "eDP-1 DP-4" "eDP-1"
run_focus
check_contains "two monitors: eDP-1 focuses DP-4" 'focus({monitor = "DP-4"})'
check_not_contains "two monitors: does not use a numeric id" 'monitor = 2'

set_monitors "eDP-1 DP-4" "DP-4"
run_focus
check_contains "two monitors: DP-4 focuses eDP-1" 'focus({monitor = "eDP-1"})'

set_monitors "eDP-1 eDP-2 DP-4" "eDP-1"
run_focus
check_contains "three monitors: eDP-1 focuses eDP-2" 'focus({monitor = "eDP-2"})'

set_monitors "eDP-1 eDP-2 DP-4" "DP-4"
run_focus
check_contains "three monitors: DP-4 wraps to eDP-1" 'focus({monitor = "eDP-1"})'

set_monitors "eDP-1" "eDP-1"
run_focus
check_not_contains "one monitor: no focus call" 'focus({monitor'

if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
