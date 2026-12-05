#!/usr/bin/env bash
# Dry-run tests for ../glasses-mode: model-aware hardware/host mappings and the
# One Pro-only OSD mode helpers.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/glasses-mode"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/glasses-mode-test.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT

SHIM="$WORK/shim"
STATE="$WORK/state"
mkdir -p "$SHIM" "$STATE"
export STATE
export SYSTEM_PROFILER="$SHIM/system_profiler"

cat >"$SHIM/system_profiler" <<'SH'
#!/usr/bin/env bash
model=$(cat "$STATE/model")
case "$model" in
  1s) printf 'Graphics/Displays:\n    XREAL 1S:\n      Resolution: test\n' ;;
  onepro) printf 'Graphics/Displays:\n    XREAL One Pro:\n      Resolution: test\n' ;;
esac
SH
chmod +x "$SHIM/system_profiler"

fail() {
  echo "FAIL: $*" >&2
  [[ -f $WORK/out ]] && cat "$WORK/out" >&2
  exit 1
}

run_ok() {
  if ! bash "$SCRIPT" "$@" >"$WORK/out" 2>&1; then
    fail "expected success: $*"
  fi
}

run_fail() {
  if bash "$SCRIPT" "$@" >"$WORK/out" 2>&1; then
    fail "expected failure: $*"
  fi
}

expect() {
  grep -qF -- "$1" "$WORK/out" || fail "missing: $1"
}

reset_1s() {
  printf '1s\n' >"$STATE/model"
  rm -f "$WORK/out"
}

reset_onepro() {
  printf 'onepro\n' >"$STATE/model"
  rm -f "$WORK/out"
}

reset_1s
run_ok --dry-run work
expect 'xreal profile apply work-1s'
expect 'glasses-profile apply 1s-balanced-close'
run_ok --dry-run focus
expect 'xreal profile apply work-1s'
expect 'glasses-profile apply 1s-comfort'
run_ok --dry-run tired
expect 'xreal profile apply productivity-1s'
expect 'glasses-profile apply 1s-comfort'
run_ok --dry-run big
expect 'xreal profile apply native-1s'
expect 'glasses-profile apply 1s-native-hidpi'
run_ok --dry-run media
expect 'xreal profile apply native-1s'
expect 'glasses-profile apply 1s-native'
run_fail --dry-run reading
expect 'One Pro only'
run_fail --dry-run standard
expect 'One Pro only'
run_ok --dry-run help
expect 'glasses-mode work'

reset_onepro
run_ok --dry-run work
expect 'xreal profile apply work-onepro'
expect 'glasses-profile apply op-workspace'
run_ok --dry-run focus
expect 'xreal profile apply work-onepro'
expect 'glasses-profile apply op-balanced-close'
run_ok --dry-run tired
expect 'xreal profile apply productivity-onepro'
expect 'glasses-profile apply op-comfort'
run_ok --dry-run big
expect 'xreal profile apply native-onepro'
expect 'glasses-profile apply op-native-hidpi'
run_ok --dry-run media
expect 'xreal profile apply native-onepro'
expect 'glasses-profile apply op-native'
run_ok --dry-run reading
expect 'xreal profile apply reading-onepro'
expect 'glasses-profile apply op-reading'
expect 'OSD: Display Mode -> Reading'
for mode in standard vivid movie; do
  run_ok --dry-run "$mode"
  expect 'xreal profile apply work-onepro'
  expect 'glasses-profile apply op-workspace'
  expect "OSD: Display Mode -> $mode"
done

echo 'glasses-mode tests passed'
