#!/usr/bin/env bash
# Tests for the Linux XREAL hardware+host mode switcher.
#
# xreal and hyprctl are stubs; the test never touches the live session.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
GLASSES_MODE="$SCRIPT_DIR/glasses-mode-linux"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/glasses-mode-linux-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
LOG="$WORK/calls"
OUT="$WORK/out"
ERR="$WORK/err"
mkdir -p "$SHIM"

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

export PATH="$SHIM:$PATH"
export LOG
unset XREAL_TRANSFORM

cat > "$SHIM/xreal" <<'SH'
#!/usr/bin/env bash
printf 'xreal %s\n' "$*" >> "$LOG"
case "${1:-}" in
  info)
    printf 'model:       %s\n' "${XREAL_TEST_MODEL:-XREAL One Pro}"
    ;;
  profile)
    if [ "${2:-}" = apply ] && [ -n "${3:-}" ]; then
      if [ -n "${XREAL_TEST_HOST:-}" ]; then
        printf 'manual: Linux host profile: %s (run from your compositor config)\n' "$XREAL_TEST_HOST"
      else
        printf 'manual: Linux host profile: hyprctl eval "TOKEN-%s" (run from your compositor config)\n' "$3"
      fi
    fi
    ;;
esac
SH

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = eval ]; then
  printf 'hyprctl eval "%s"\n' "${2:-}" >> "$LOG"
else
  printf 'hyprctl %s\n' "$*" >> "$LOG"
fi
SH

chmod +x "$SHIM"/*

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

check_out_contains() {
  local label=$1 needle=$2
  if grep -Fq -- "$needle" "$OUT"; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s (missing: %s)\n' "$label" "$needle"
    FAIL=1
  fi
}

run_mode() {
  : > "$LOG"
  : > "$OUT"
  : > "$ERR"
  XREAL_TEST_MODEL="${XREAL_TEST_MODEL:-XREAL One Pro}" \
    "$GLASSES_MODE" "$@" >"$OUT" 2>"$ERR"
  printf '%s' "$?"
}

run_mode_model() {
  local model=$1
  shift
  XREAL_TEST_MODEL="$model" run_mode "$@"
}

# work uses the work profile and executes its Linux host command
rc=$(run_mode work)
check_eq "work exits 0" 0 "$rc"
check_contains "work applies work-onepro" "xreal profile apply work-onepro"
check_contains "work runs the work host command" 'hyprctl eval "TOKEN-work-onepro"'

# Linux host profile commands expand the configured XREAL orientation.
host="hyprctl eval \"hl.monitor({output='desc:Nreal XREAL One Pro', mode='1920x1080@120', position='auto-center-up', scale=1, transform=\${XREAL_TRANSFORM:-0}})\""
rc=$(XREAL_TEST_HOST="$host" run_mode work)
check_eq "unset transform host command exits 0" 0 "$rc"
check_contains "unset XREAL_TRANSFORM defaults to native orientation" 'transform=0})'
rc=$(XREAL_TEST_HOST="$host" XREAL_TRANSFORM=2 run_mode work)
check_eq "configured transform host command exits 0" 0 "$rc"
check_contains "configured XREAL_TRANSFORM=2 is passed to Hyprland" 'transform=2})'
check_not_contains "host command expands the transform placeholder" '${XREAL_TRANSFORM'

# focus maps to the comfort profile
rc=$(run_mode focus)
check_eq "focus exits 0" 0 "$rc"
check_contains "focus applies comfort-onepro" "xreal profile apply comfort-onepro"

# tired maps to productivity
rc=$(run_mode tired)
check_eq "tired exits 0" 0 "$rc"
check_contains "tired applies productivity-onepro" "xreal profile apply productivity-onepro"

# big and media map to native
rc=$(run_mode big)
check_eq "big exits 0" 0 "$rc"
check_contains "big applies native-onepro" "xreal profile apply native-onepro"

rc=$(run_mode media)
check_eq "media exits 0" 0 "$rc"
check_contains "media applies native-onepro" "xreal profile apply native-onepro"

# reading is One Pro only
rc=$(run_mode reading)
check_eq "reading exits 0" 0 "$rc"
check_contains "reading applies reading-onepro" "xreal profile apply reading-onepro"
check_out_contains "reading prints the OSD hint" "Display Mode: Reading"

# image modes
rc=$(run_mode standard)
check_eq "standard exits 0" 0 "$rc"
check_contains "standard applies work-onepro" "xreal profile apply work-onepro"
check_out_contains "standard prints the OSD hint" "Display Mode: standard"

# any non-One-Pro model is refused
rc=$(run_mode_model "XREAL Other" work)
check_eq "unsupported model fails" 1 "$rc"
if grep -Fq "One Pro only" "$ERR"; then
  printf 'PASS unsupported model mentions One Pro only\n'
else
  printf 'FAIL unsupported model mentions One Pro only\n'
  FAIL=1
fi

# dry run never calls hyprctl, wherever the flag appears
rc=$(run_mode --dry-run work)
check_eq "dry run exits 0" 0 "$rc"
check_contains "dry run passes --dry-run" "xreal profile apply work-onepro --dry-run"
check_not_contains "dry run does not call hyprctl" "hyprctl eval"

rc=$(run_mode work --dry-run)
check_eq "trailing dry run exits 0" 0 "$rc"
check_contains "trailing dry run passes --dry-run" "xreal profile apply work-onepro --dry-run"
check_not_contains "trailing dry run does not call hyprctl" "hyprctl eval"

rc=$(run_mode work extra)
check_eq "extra argument fails" 2 "$rc"

if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
