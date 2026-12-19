#!/usr/bin/env bash
# Regression checks for the XREAL One Pro Linux host commands.
#
# Hyprland 0.57 uses the Lua config parser, which rejects `hyprctl keyword`.
# The monitor description includes the EDID vendor prefix, and the glasses
# belong above the laptop screen.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
FILE="$SCRIPT_DIR/xreal-profiles.toml"

FAIL=0
check_eq() {
  local label=$1 want=$2 got=$3
  if [ "$want" = "$got" ]; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$label" "$want" "$got"
    FAIL=1
  fi
}

check_contains() {
  local label=$1 needle=$2
  if grep -Fq -- "$needle" "$FILE"; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s (missing: %s)\n' "$label" "$needle"
    FAIL=1
  fi
}

check_not_contains() {
  local label=$1 needle=$2
  if grep -Fq -- "$needle" "$FILE"; then
    printf 'FAIL %s (unexpected: %s)\n' "$label" "$needle"
    FAIL=1
  else
    printf 'PASS %s\n' "$label"
  fi
}

linux_count=$(grep -c '^linux = ' "$FILE")
check_eq "all five profiles have Linux host commands" 5 "$linux_count"

check_not_contains "no hyprctl keyword" "hyprctl keyword"
check_not_contains "no 1S host commands" "desc:Nreal XREAL 1S"
check_contains "uses hyprctl eval" "hyprctl eval"
check_contains "positions the glasses above" "position='auto-center-up'"
check_contains "One Pro uses the full description" "desc:Nreal XREAL One Pro"

bad_lines=0
while IFS= read -r line; do
  case "$line" in
    *"hyprctl eval"*"desc:Nreal XREAL One Pro"*"position='auto-center-up'"*) ;;
    *)
      printf 'FAIL Linux host line lacks eval/position/One Pro: %s\n' "$line"
      bad_lines=$((bad_lines + 1))
      ;;
  esac
done < <(grep '^linux = ' "$FILE")
check_eq "every Linux host line has eval, position and One Pro" 0 "$bad_lines"

check_eq "one 90 Hz host command" 1 "$(grep '^linux = ' "$FILE" | grep -c '@90' || true)"
check_eq "four 120 Hz host commands" 4 "$(grep '^linux = ' "$FILE" | grep -c '@120' || true)"
check_eq "three scale-1 host commands" 3 "$(grep '^linux = ' "$FILE" | grep -Fc 'scale=1, transform=${XREAL_TRANSFORM:-0}})' || true)"
check_eq "one 1.2 host command" 1 "$(grep '^linux = ' "$FILE" | grep -Fc 'scale=1.2, transform=${XREAL_TRANSFORM:-0}})' || true)"
check_eq "one 1.5 host command" 1 "$(grep '^linux = ' "$FILE" | grep -Fc 'scale=1.5, transform=${XREAL_TRANSFORM:-0}})' || true)"
bad_transform=$(grep '^linux = ' "$FILE" | grep -Fvc 'transform=${XREAL_TRANSFORM:-0}' || true)
check_eq "every Linux command has configurable XREAL transform" 0 "$bad_transform"

bad_onepro=$(grep '^linux = ' "$FILE" | grep 'desc:Nreal XREAL One Pro' | grep -vc "1920x1080" || true)
check_eq "all One Pro commands use 1920x1080" 0 "$bad_onepro"

hardcoded=$(grep '^linux = ' "$FILE" | grep -vc "hyprctl eval" || true)
check_eq "every Linux command uses hyprctl eval" 0 "$hardcoded"

if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
