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
LID_FILE="$WORK/lid"
HOME_DIR="$WORK/home"
mkdir -p "$SHIM" "$RUNTIME/hypr/live-instance" "$HOME_DIR/.config/quickshell/shell" "$HOME_DIR/.cache"
printf 'state: open\n' > "$LID_FILE"
printf 'Book Mode (Single)\n' > "$HOME_DIR/.cache/hypr-layout"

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
  *is-enabled*quickshell-shell.service*)
    [ "${QUICKSHELL_ENABLED:-0}" = 1 ] && exit 0 || exit 1
    ;;
  *is-enabled*) exit 1 ;;
  *is-active*quickshell-shell.service*)
    [ -e "$QUICKSHELL_ACTIVE_FILE" ] && exit 0 || exit 3
    ;;
  *"restart quickshell-shell.service"*)
    touch "$QUICKSHELL_ACTIVE_FILE"
    exit 0
    ;;
  *"start quickshell-shell.service"*)
    touch "$QUICKSHELL_ACTIVE_FILE"
    exit 0
    ;;
  *) exit 0 ;;
esac
SH

for cmd in swaync-client hypr-waybar-toggle hypr-profile yb-mode notify-send; do
  cat > "$SHIM/$cmd" <<'SH'
#!/usr/bin/env bash
printf '%s %s\n' "$(basename "$0")" "$*" >> "$LOG"
exit 0
SH
done

cat > "$SHIM/sleep" <<'SH'
#!/usr/bin/env bash
printf 'sleep %s\n' "$*" >> "$LOG"
if [ "${TEST_CLOSE_LID_ON_SLEEP:-0}" = 1 ] && [ "${1:-}" = 1 ]; then
  printf 'state: closed\n' > "$HYPR_RELOAD_LID_STATE"
  mkdir -p "$XDG_RUNTIME_DIR/yb-mode"
  touch "$XDG_RUNTIME_DIR/yb-mode/backpack"
fi
exit 0
SH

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
    HOME="$HOME_DIR" HYPR_RELOAD_LID_STATE="$LID_FILE" \
    QUICKSHELL_ACTIVE_FILE="$RUNTIME/quickshell.active" \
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

set_lid() { printf 'state: %s\n' "$1" > "$LID_FILE"; }
clear_overlay() { rm -rf "$RUNTIME/yb-mode"; }

case_reload_overlay_aware() {
  echo "== overlay-aware profile restore =="
  reset_runtime
  clear_overlay
  set_lid closed
  # A closed lid and a latch created during the settle delay must both stop
  # the ordinary profile restore and reassert yb-mode's overlay.
  run_script
  grep -q '^yb-mode prepare-sleep$' "$LOG" &&
    ok "closed lid reasserts overlay instead of profile" ||
    bad "closed lid reasserts overlay instead of profile" "calls: $(tr '\n' ';' < "$LOG")"
  grep -q '^hypr-profile ' "$LOG" &&
    bad "closed lid skips saved profile" "calls: $(tr '\n' ';' < "$LOG")" ||
    ok "closed lid skips saved profile"
  grep -q '^sleep 1$' "$LOG" &&
    bad "closed lid reasserts without profile delay" "calls: $(tr '\n' ';' < "$LOG")" ||
    ok "closed lid reasserts without profile delay"

  reset_runtime
  clear_overlay
  set_lid open
  run_script
  grep -q '^hypr-profile restore$' "$LOG" &&
    ok "open lid without overlay restores saved profile" ||
    bad "open lid without overlay restores saved profile" "calls: $(tr '\n' ';' < "$LOG")"

  reset_runtime
  mkdir -p "$RUNTIME/yb-mode"
  touch "$RUNTIME/yb-mode/backpack"
  set_lid open
  run_script
  grep -q '^yb-mode resume-sleep$' "$LOG" &&
    ok "latched overlay on open lid reasserts via resume-sleep" ||
    bad "latched overlay on open lid reasserts via resume-sleep" "calls: $(tr '\n' ';' < "$LOG")"
  grep -q '^hypr-profile ' "$LOG" &&
    bad "latched overlay skips profile while open" "calls: $(tr '\n' ';' < "$LOG")" ||
    ok "latched overlay skips profile while open"

  reset_runtime
  clear_overlay
  set_lid open
  run_script TEST_CLOSE_LID_ON_SLEEP=1
  grep -q '^sleep 1$' "$LOG" &&
    grep -q '^yb-mode prepare-sleep$' "$LOG" &&
    ! grep -q '^hypr-profile ' "$LOG" &&
    ok "lid closing during settle delay skips profile and reasserts overlay" ||
    bad "lid closing during settle delay skips profile and reasserts overlay" \
      "calls: $(tr '\n' ';' < "$LOG")"
  clear_overlay
  set_lid open

  # No saved profile: reload must not open/block on an interactive selector
  # or retain the overlay lock after the reload finishes.
  rm -f "$HOME_DIR/.cache/hypr-layout"
  reset_runtime
  clear_overlay
  set_lid open
  run_script
  grep -q '^hypr-profile ' "$LOG" &&
    bad "missing profile cache skips hypr-profile restore" "calls: $(tr '\n' ';' < "$LOG")" ||
    ok "missing profile cache skips hypr-profile restore"
  if [ "$RUN_EXIT" -eq 0 ] && flock -n "$RUNTIME/yb-mode/backpack.lock" true 2>/dev/null; then
    ok "missing profile cache leaves overlay lock available"
  else
    bad "missing profile cache leaves overlay lock available" "exit $RUN_EXIT or lock held"
  fi
  printf 'Book Mode (Single)\n' > "$HOME_DIR/.cache/hypr-layout"
}

case_quickshell_hash_includes_js() {
  echo "== quickshell reload hash includes JS =="
  reset_runtime
  clear_overlay
  set_lid open
  rm -f "$RUNTIME/quickshell.active" "$RUNTIME/quickshell-qml.sha256"
  printf 'import QtQuick 2\n' > "$HOME_DIR/.config/quickshell/shell/shell.qml"
  printf 'function bankWorkspaces() { return []; }\n' > "$HOME_DIR/.config/quickshell/shell/bank.js"

  run_script QUICKSHELL_ENABLED=1
  grep -q 'systemctl --user restart quickshell-shell.service' "$LOG" &&
    ok "first reload restarts Quickshell" ||
    bad "first reload restarts Quickshell" "calls: $(tr '\n' ';' < "$LOG")"
  [ -s "$RUNTIME/quickshell-qml.sha256" ] &&
    ok "reload writes Quickshell fingerprint" ||
    bad "reload writes Quickshell fingerprint" "missing hash file"

  run_script QUICKSHELL_ENABLED=1
  grep -q 'systemctl --user restart quickshell-shell.service' "$LOG" &&
    bad "unchanged Quickshell skips restart" "calls: $(tr '\n' ';' < "$LOG")" ||
    ok "unchanged Quickshell skips restart"

  printf 'function bankWorkspaces() { return [1]; }\n' > "$HOME_DIR/.config/quickshell/shell/bank.js"
  run_script QUICKSHELL_ENABLED=1
  grep -q 'systemctl --user restart quickshell-shell.service' "$LOG" &&
    ok "bank.js change restarts Quickshell" ||
    bad "bank.js change restarts Quickshell" "calls: $(tr '\n' ';' < "$LOG")"
  rm -f "$RUNTIME/quickshell.active" "$RUNTIME/quickshell-qml.sha256"
}

case_reload_overlay_aware
case_quickshell_hash_includes_js

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if (( fail > 0 )); then
  printf 'scratch kept for inspection: %s\n' "$WORK"
  exit 1
fi
