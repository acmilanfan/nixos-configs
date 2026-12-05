#!/usr/bin/env bash
# Regression checks for the XREAL Linux host commands.
#
# Hyprland 0.57 uses the Lua config parser, which rejects `hyprctl keyword`.
# The monitor descriptions include the EDID vendor prefix, and the glasses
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
check_eq "all nine profiles have Linux host commands" 9 "$linux_count"

check_not_contains "no hyprctl keyword" "hyprctl keyword"
check_contains "uses hyprctl eval" "hyprctl eval"
check_contains "positions the glasses above" "position='auto-center-up'"
check_contains "1S uses the full description" "desc:Nreal XREAL 1S"
check_contains "One Pro uses the full description" "desc:Nreal XREAL One Pro"

bad_lines=0
while IFS= read -r line; do
  case "$line" in
    *"hyprctl eval"*"position='auto-center-up'"*) ;;
    *)
      printf 'FAIL Linux host line lacks eval/position: %s\n' "$line"
      bad_lines=$((bad_lines + 1))
      ;;
  esac
done < <(grep '^linux = ' "$FILE")
check_eq "every Linux host line has eval and position" 0 "$bad_lines"

check_eq "one 90 Hz host command" 1 "$(grep '^linux = ' "$FILE" | grep -c '@90' || true)"
check_eq "eight 120 Hz host commands" 8 "$(grep '^linux = ' "$FILE" | grep -c '@120' || true)"
check_eq "five scale-1 host commands" 5 "$(grep '^linux = ' "$FILE" | grep -c 'scale=1})' || true)"
check_eq "one 1.4286 host command" 1 "$(grep '^linux = ' "$FILE" | grep -c 'scale=1.4286})' || true)"
check_eq "one 1.2 host command" 1 "$(grep '^linux = ' "$FILE" | grep -c 'scale=1.2})' || true)"
check_eq "two 1.5 host commands" 2 "$(grep '^linux = ' "$FILE" | grep -c 'scale=1.5})' || true)"

ones=$(grep '^linux = ' "$FILE" | grep -c 'desc:Nreal XREAL 1S' || true)
onepros=$(grep '^linux = ' "$FILE" | grep -c 'desc:Nreal XREAL One Pro' || true)
check_eq "four 1S host commands" 4 "$ones"
check_eq "five One Pro host commands" 5 "$onepros"

bad_1s=$(grep '^linux = ' "$FILE" | grep 'desc:Nreal XREAL 1S' | grep -vc "1920x1200" || true)
bad_onepro=$(grep '^linux = ' "$FILE" | grep 'desc:Nreal XREAL One Pro' | grep -vc "1920x1080" || true)
check_eq "all 1S commands use 1920x1200" 0 "$bad_1s"
check_eq "all One Pro commands use 1920x1080" 0 "$bad_onepro"

hardcoded=$(grep '^linux = ' "$FILE" | grep -vc "hyprctl eval" || true)
check_eq "every Linux command uses hyprctl eval" 0 "$hardcoded"

if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
