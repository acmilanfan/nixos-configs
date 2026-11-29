#!/usr/bin/env bash
# Tests for ../hypr-reload-desktop Hyprland instance discovery.
#
# Contract under test:
#   - a shell with no HYPRLAND_INSTANCE_SIGNATURE (systemd tmux, SSH) still
#     reloads the live instance found under $XDG_RUNTIME_DIR/hypr
#   - a stale signature, whether its directory is gone or dead, is replaced
#     by the live instance
#   - a valid signature is used as-is
#   - no signature and no live instance does nothing (TTY, another desktop)
#   - a dead compositor IPC socket does nothing
#
# The systemd tmux server does not inherit HYPRLAND_INSTANCE_SIGNATURE, and
# tmux's update-environment does not carry it, so `sup` silently skipped the
# desktop reload until the script learned to discover the instance itself.
#
# Usage: bash nixos/home-manager/common/scripts/tests/hypr-reload-desktop.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/hypr-reload-desktop"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/hypr-reload-desktop-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
SHIM="$WORK/bin"
LOG="$WORK/calls"
RUNTIME="$WORK/run"
mkdir -p "$SHIM" "$RUNTIME/hypr/live-instance"

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf 'hyprctl %s sig=%s\n' "$*" "${HYPRLAND_INSTANCE_SIGNATURE-<unset>}" >> "$LOG"
if [ "${1:-}" = version ]; then
  [ "${HYPRLAND_INSTANCE_SIGNATURE-}" = live-instance ] && exit 0
  exit 1
fi
exit 0
SH

cat > "$SHIM/systemctl" <<'SH'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$LOG"
case "$*" in
  *is-enabled*) exit 1 ;;
  *) exit 0 ;;
esac
SH

for cmd in swaync-client hypr-waybar-toggle hypr-profile notify-send sleep; do
  cat > "$SHIM/$cmd" <<'SH'
#!/usr/bin/env bash
printf '%s %s\n' "$(basename "$0")" "$*" >> "$LOG"
exit 0
SH
done

chmod +x "$SHIM"/*
export LOG

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
bad() {
  printf 'FAIL  %s\n      %s\n' "$1" "$2"
  fail=$((fail + 1))
}

# run_script [env assignments...] — runs without inheriting a signature.
run_script() {
  : > "$LOG"
  env -u HYPRLAND_INSTANCE_SIGNATURE "$@" \
    PATH="$SHIM:$PATH" XDG_RUNTIME_DIR="$RUNTIME" LOG="$LOG" \
    bash "$SCRIPT" > "$WORK/out" 2>&1
  RUN_EXIT=$?
}

reset_runtime() {
  rm -rf "$RUNTIME/hypr"
  mkdir -p "$RUNTIME/hypr/live-instance"
}

case_missing_signature() {
  echo "== missing signature finds the live instance =="
  reset_runtime
  run_script
  [[ "$RUN_EXIT" -eq 0 ]] &&
    ok "exits 0" ||
    bad "exits 0" "exit $RUN_EXIT"
  grep -q 'hyprctl reload sig=live-instance' "$LOG" &&
    ok "reloads the live instance" ||
    bad "reloads the live instance" "calls: $(tr '\n' ';' < "$LOG")"
  grep -q '^notify-send .* Desktop Components reloaded$' "$LOG" &&
    ok "reports the reload" ||
    bad "reports the reload" "calls: $(tr '\n' ';' < "$LOG")"
}

case_stale_signature() {
  echo "== missing runtime dir is replaced by the live instance =="
  reset_runtime
  run_script HYPRLAND_INSTANCE_SIGNATURE=dead-instance
  grep -q 'hyprctl reload sig=live-instance' "$LOG" &&
    ok "reloads the live instance" ||
    bad "reloads the live instance" "calls: $(tr '\n' ';' < "$LOG")"
}

case_dead_signature() {
  echo "== dead signature is replaced by the live instance =="
  reset_runtime
  mkdir -p "$RUNTIME/hypr/dead-instance"
  touch -d '1 minute ago' "$RUNTIME/hypr/live-instance"
  run_script HYPRLAND_INSTANCE_SIGNATURE=dead-instance
  grep -q 'hyprctl version sig=dead-instance' "$LOG" &&
    ok "tries the inherited signature" ||
    bad "tries the inherited signature" "calls: $(tr '\n' ';' < "$LOG")"
  grep -q 'hyprctl reload sig=live-instance' "$LOG" &&
    ok "reloads the live instance" ||
    bad "reloads the live instance" "calls: $(tr '\n' ';' < "$LOG")"
}

case_valid_signature() {
  echo "== a valid signature is used as-is =="
  reset_runtime
  run_script HYPRLAND_INSTANCE_SIGNATURE=live-instance
  grep -q 'hyprctl reload sig=live-instance' "$LOG" &&
    ok "reloads the inherited instance" ||
    bad "reloads the inherited instance" "calls: $(tr '\n' ';' < "$LOG")"
}

case_no_instance() {
  echo "== no instance means no reload =="
  rm -rf "$RUNTIME/hypr"
  run_script
  [[ "$RUN_EXIT" -eq 0 ]] &&
    ok "exits 0" ||
    bad "exits 0" "exit $RUN_EXIT"
  [[ -s "$LOG" ]] &&
    bad "does not touch the compositor" "calls: $(tr '\n' ';' < "$LOG")" ||
    ok "does not touch the compositor"
}

case_dead_instance() {
  echo "== a dead IPC socket means no reload =="
  rm -rf "$RUNTIME/hypr"
  mkdir -p "$RUNTIME/hypr/dead-instance"
  run_script
  [[ "$RUN_EXIT" -eq 0 ]] &&
    ok "exits 0" ||
    bad "exits 0" "exit $RUN_EXIT"
  grep -q 'hyprctl reload' "$LOG" &&
    bad "does not reload a dead instance" "calls: $(tr '\n' ';' < "$LOG")" ||
    ok "does not reload a dead instance"
}

case_missing_signature
case_stale_signature
case_dead_signature
case_valid_signature
case_no_instance
case_dead_instance

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if (( fail > 0 )); then
  printf 'scratch kept for inspection: %s\n' "$WORK"
  exit 1
fi
