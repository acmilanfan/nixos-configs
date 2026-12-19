#!/usr/bin/env bash
# Tests for the Yoga Book dock-state watcher / mode selector.
#
# Hyprland, swaybg, wvkbd, yb-touchpad, systemctl and pkill are stubs. The
# sysfs keyboard_position file and runtime dirs are temporary, so the test
# never touches the live session.
#
# Usage: bash nixos/home-manager/common/scripts/tests/yb-mode.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
YB_MODE="$SCRIPT_DIR/yb-mode"
REAL_MV=$(command -v mv)
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/yb-mode-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
STATE="$WORK/state"
LOG="$WORK/calls"
RUN="$WORK/run"
mkdir -p "$SHIM" "$STATE" "$RUN"

DAEMON_PID=""
cleanup() {
  local pid file
  [ -n "$DAEMON_PID" ] && kill "$DAEMON_PID" 2>/dev/null || true
  for file in "$RUN/yb-touchpad/pid" "$RUN/wvkbd.pid"; do
    [ -r "$file" ] || continue
    pid=$(cat "$file" 2>/dev/null || true)
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

export XDG_RUNTIME_DIR="$RUN"
export YB_MODE_RUNTIME_DIR="$RUN"
export YB_MODE_SYSFS_GLOB="$WORK/wmi/*/keyboard_position"
export YB_MODE_WVKBD="$SHIM/wvkbd-mobintl"
export YB_MODE_LID_STATE="$WORK/lid-state"
export YB_MODE_RESTORE_WAIT=1
export XREAL_TRANSFORM=0
export STATE LOG
export PATH="$SHIM:$PATH"

printf 'state: open\n' > "$YB_MODE_LID_STATE"
set_lid() { printf 'state: %s\n' "$1" > "$YB_MODE_LID_STATE"; }

mkdir -p "$WORK/wmi/dev1"
SIGNAL="$WORK/wmi/dev1/keyboard_position"

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf 'hyprctl %s\n' "$*" >> "$LOG"
case "${1:-}" in
  instances) echo '[{"instance":"test","wl_socket":"wayland-test"}]' ;;
  monitors)
    if [ -f "$STATE/monitors.hang" ]; then sleep 2; fi
    if [ -f "$STATE/monitors.fail" ]; then exit 1; fi
    if [ -s "$STATE/deferred-disables" ] && [ -f "$STATE/allow-deferred-disable" ]; then
      for m in $(cat "$STATE/deferred-disables"); do
        jq --arg m "$m" 'map(if .name == $m then .disabled = true else . end)' \
          "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
          mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
      done
      : > "$STATE/deferred-disables"
    fi
    if [ "${2:-}" = all ]; then
      cat "$STATE/monitors.json"
      if [ -f "$STATE/monitors.after-all" ]; then
        mv "$STATE/monitors.after-all" "$STATE/monitors.json"
      fi
    else
      jq 'map(select(.disabled != true))' "$STATE/monitors.json"
    fi
    ;;
  workspaces) cat "$STATE/workspaces.json" ;;
  workspacerules) cat "$STATE/workspacerules.json" ;;
  clients) cat "$STATE/clients.json" ;;
  eval)
    if [ -n "${YB_TEST_HYPRCTL_EVAL_FAIL:-}" ]; then exit 1; fi
    if [ -n "${YB_TEST_HYPRCTL_FAIL_FILE:-}" ] && [ -f "$YB_TEST_HYPRCTL_FAIL_FILE" ]; then
      while IFS= read -r pat; do
        [ -n "$pat" ] || continue
        case "hyprctl eval $*" in *"$pat"*) exit 1 ;; esac
      done < "$YB_TEST_HYPRCTL_FAIL_FILE"
    fi
    if [ -f "$STATE/block-eval.pattern" ] && [ ! -e "$STATE/eval-unblocked" ]; then
      pat=$(cat "$STATE/block-eval.pattern")
      case "$*" in
        *"$pat"*)
          touch "$STATE/eval-blocked"
          while [ ! -e "$STATE/eval-release" ]; do sleep 0.02; done
          touch "$STATE/eval-unblocked"
          ;;
      esac
    fi
    if [ "${YB_TEST_APPLY_MONITOR_EVAL:-0}" = 1 ] && [ -f "$STATE/monitors.json" ]; then
      case "$*" in
        *'hl.monitor({output="'*'",disabled=true})'*)
          mon=$(printf '%s\n' "$*" | sed -n 's/.*output="\([^"]*\)",disabled=true.*/\1/p')
          if [ -n "$mon" ]; then
            if [ "${YB_TEST_DEFER_DISABLE:-0}" = 1 ]; then
              printf '%s\n' "$mon" >> "$STATE/deferred-disables"
            else
              jq --arg m "$mon" 'map(if .name == $m then .disabled = true else . end)' \
                "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
                mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
            fi
            if [ -f "$STATE/fail-monitors-after-disable" ]; then
              touch "$STATE/monitors.fail"
            fi
          fi
          ;;
        *'disabled=false'*)
          mon=$(printf '%s\n' "$*" | sed -n 's/.*output="\([^"]*\)".*/\1/p')
          mode=$(printf '%s\n' "$*" | sed -n 's/.*mode="\([^"]*\)".*/\1/p')
          pos=$(printf '%s\n' "$*" | sed -n 's/.*position="\([^"]*\)".*/\1/p')
          scale=$(printf '%s\n' "$*" | sed -n 's/.*scale=\([^,}]*\).*/\1/p')
          trans=$(printf '%s\n' "$*" | sed -n 's/.*transform=\([^,}]*\).*/\1/p')
          if [ -n "$mon" ] && [ -n "$mode" ] && [ -n "$pos" ]; then
            w=${mode%x*}; rest=${mode#*x}; h=${rest%@*}; hz=${mode##*@}
            x=${pos%x*}; y=${pos#*x}
            jq --arg m "$mon" --argjson w "$w" --argjson h "$h" --argjson hz "$hz" \
              --argjson x "$x" --argjson y "$y" --argjson sc "${scale:-1}" --argjson tr "${trans:-0}" '
              map(select(.name != $m)) + [{name:$m,width:$w,height:$h,refreshRate:$hz,
                x:$x,y:$y,scale:$sc,transform:$tr,disabled:false,focused:false,description:"",
                make:"",model:"",activeWorkspace:{id:1,name:"1"},
                specialWorkspace:{address:"",type:"",name:""}}]
              | sort_by(.name)
            ' "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
              mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
          fi
          ;;
      esac
    fi
    echo 'ok'
    ;;
  dispatch) echo 'ok' ;;
  *) echo "unexpected hyprctl: $*" >&2; exit 1 ;;
esac
SH

cat > "$SHIM/nohup" <<'SH'
#!/usr/bin/env bash
printf 'nohup %s\n' "$*" >> "$LOG"
if [ "${YB_TEST_NOHUP_FD_CHECK:-0}" = 1 ]; then
  if [ -e /proc/self/fd/9 ]; then
    printf 'fd9-leaked\n' > "$STATE/fd-leak"
  fi
  sleep 0.2
fi
SH

cat > "$SHIM/mv" <<SH
#!/usr/bin/env bash
if [ -n "\${YB_TEST_FAIL_MV_TARGET:-}" ]; then
  for arg in "\$@"; do
    if [ "\$arg" = "\$YB_TEST_FAIL_MV_TARGET" ]; then
      printf 'mv failed for test: %s\n' "\$arg" >&2
      exit 1
    fi
  done
fi
exec "$REAL_MV" "\$@"
SH

cat > "$SHIM/swaybg" <<'SH'
#!/usr/bin/env bash
printf 'swaybg %s\n' "$*" >> "$LOG"
sleep 0.3
SH

cat > "$SHIM/wvkbd-mobintl" <<'SH'
#!/usr/bin/env bash
printf 'wvkbd-mobintl %s\n' "$*" >> "$LOG"
sleep 0.3
SH

cat > "$SHIM/yb-touchpad" <<'SH'
#!/usr/bin/env bash
printf 'yb-touchpad %s\n' "$*" >> "$LOG"
if [ "${1:-}" = window ]; then
  mkdir -p "$XDG_RUNTIME_DIR/yb-touchpad"
  printf '%s\n' "$$" > "$XDG_RUNTIME_DIR/yb-touchpad/pid"
  trap 'exit 0' TERM
  while :; do sleep 0.1; done
fi
SH

cat > "$SHIM/systemctl" <<'SH'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$LOG"
SH

cat > "$SHIM/pkill" <<'SH'
#!/usr/bin/env bash
printf 'pkill %s\n' "$*" >> "$LOG"
SH

cat > "$SHIM/waybar" <<'SH'
#!/usr/bin/env bash
printf 'waybar %s\n' "$*" >> "$LOG"
sleep 0.3
SH

cat > "$SHIM/pgrep" <<'SH'
#!/usr/bin/env bash
printf 'pgrep %s\n' "$*" >> "$LOG"
if [[ "$1" == -f && "$2" == *quickshell* && -n "${YB_TEST_QS:-}" ]]; then
  exit 0
fi
exit 1
SH

chmod +x "$SHIM"/*

cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","x":0,"y":0,"width":2880,"height":1800,"scale":1.6,"focused":true,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":1,"name":"eDP-2","x":0,"y":1130,"width":2880,"height":1800,"scale":1.6,"focused":false,
   "activeWorkspace":{"id":10,"name":"10"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON

cat > "$STATE/clients.json" <<'JSON'
[
  {"address":"0xabc","monitor":1,"workspace":{"id":-1337,"name":"yb-pad"}}
]
JSON

cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-2","windows":1},
  {"id":2,"name":"2","monitor":"eDP-2","windows":0},
  {"id":3,"name":"3","monitor":"eDP-1","windows":1},
  {"id":4,"name":"4","monitor":"eDP-1","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON

cat > "$STATE/workspacerules.dual.json" <<'JSON'
[
  {"workspaceString":"1","monitor":"eDP-2"},
  {"workspaceString":"2","monitor":"eDP-2"},
  {"workspaceString":"3","monitor":"eDP-2"},
  {"workspaceString":"4","monitor":"eDP-2"},
  {"workspaceString":"5","monitor":"eDP-2"},
  {"workspaceString":"6","monitor":"eDP-2"},
  {"workspaceString":"7","monitor":"eDP-2"},
  {"workspaceString":"8","monitor":"eDP-2"},
  {"workspaceString":"9","monitor":"eDP-2"},
  {"workspaceString":"10","monitor":"eDP-2"},
  {"workspaceString":"11","monitor":"eDP-1"},
  {"workspaceString":"12","monitor":"eDP-1"},
  {"workspaceString":"13","monitor":"eDP-1"},
  {"workspaceString":"14","monitor":"eDP-1"},
  {"workspaceString":"15","monitor":"eDP-1"},
  {"workspaceString":"16","monitor":"eDP-1"},
  {"workspaceString":"17","monitor":"eDP-1"},
  {"workspaceString":"18","monitor":"eDP-1"},
  {"workspaceString":"19","monitor":"eDP-1"},
  {"workspaceString":"20","monitor":"eDP-1"}
]
JSON

jq 'map(if (.workspaceString | test("^([1-9]|1[0-9]|20)$"))
  then .monitor = "eDP-1" else . end)' \
  "$STATE/workspacerules.dual.json" > "$STATE/workspacerules.top.json"
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"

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
  if grep -Fq "$needle" "$LOG"; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s (missing: %s)\n' "$label" "$needle"
    FAIL=1
  fi
}

check_not_contains() {
  local label=$1 needle=$2
  if grep -Fq "$needle" "$LOG"; then
    printf 'FAIL %s (unexpected: %s)\n' "$label" "$needle"
    FAIL=1
  else
    printf 'PASS %s\n' "$label"
  fi
}

set_signal() { printf '%s\n' "$1" > "$SIGNAL"; }
status() { "$YB_MODE" status; }
daemon_once() { YB_MODE_ONCE=1 "$YB_MODE" daemon >/dev/null; }
mode_apply() { "$YB_MODE" "$1" >/dev/null; daemon_once; }
wait_for_log() {
  local needle=$1
  for _ in {1..100}; do
    grep -Fq "$needle" "$LOG" && return 0
    sleep 0.02
  done
  return 1
}
set_bottom_active() {
  jq --argjson id "$1" --arg name "$2" \
    'map(if .name == "eDP-2" then .activeWorkspace = {id: $id, name: $name} else . end)' \
    "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
    mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
}
set_bottom_transform() {
  jq --argjson t "$1" \
    'map(if .name == "eDP-2" then .transform = $t else . end)' \
    "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
    mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
}
set_bottom_special() {
  jq --arg name "$1" \
    'map(if .name == "eDP-2" then .specialWorkspace = {address: $name, type: (if $name == "" then "" else "special" end), name: $name} else . end)' \
    "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
    mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
}
add_xreal() {
  jq '. + [{"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro","serial":"TESTSERIAL",
    "x":-60,"y":-1080,"width":1920,"height":1080,"scale":1,
    "refreshRate":90.0,"focused":false,
    "activeWorkspace":{"id":21,"name":"21"},
    "specialWorkspace":{"address":"","type":"","name":""}}]' \
    "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
    mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
}
set_xreal_y() {
  jq --argjson y "$1" 'map(if .name == "DP-4" then .y = $y else . end)' \
    "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
    mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
}
remove_xreal() {
  jq 'map(select(.name != "DP-4"))' "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
    mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
}
set_xreal_rules() {
  jq 'map(if (.workspaceString | test("^([1-9]|10)$")) then .monitor = "DP-4" else . end)' \
    "$STATE/workspacerules.dual.json" > "$STATE/workspacerules.json"
}

# --- signal mapping ---------------------------------------------------------
set_signal 2
check_eq "lower dock status" "signal=docked-lower mode=laptop override=auto" "$(status)"
set_signal 1
check_eq "upper dock status" "signal=docked-upper mode=laptop override=auto" "$(status)"
set_signal 0
check_eq "detached status" "signal=detached mode=dual override=auto" "$(status)"

rm -f "$SIGNAL"
check_eq "missing signal is unknown" "signal=unknown mode=dual override=auto" "$(status)"
printf '9\n' > "$SIGNAL"
check_eq "invalid signal is unknown" "signal=unknown mode=dual override=auto" "$(status)"

# --- manual override and auto ---------------------------------------------
set_signal 2
"$YB_MODE" dual >/dev/null
check_eq "manual dual override" "signal=docked-lower mode=dual override=dual" "$(status)"
"$YB_MODE" auto >/dev/null
check_eq "auto returns to laptop" "signal=docked-lower mode=laptop override=auto" "$(status)"
"$YB_MODE" virtual-laptop >/dev/null
check_eq "manual virtual-laptop override" "signal=docked-lower mode=virtual-laptop override=virtual-laptop" "$(status)"
"$YB_MODE" auto >/dev/null

# --- daemon state files ----------------------------------------------------
set_signal 2
daemon_once
check_eq "daemon writes signal" "2" "$(cat "$YB_MODE_RUNTIME_DIR/signal")"
check_eq "daemon writes mode" "laptop" "$(cat "$YB_MODE_RUNTIME_DIR/mode")"

# A manual override survives the first daemon iteration...
set_signal 2
"$YB_MODE" dual >/dev/null
daemon_once
check_eq "manual survives first daemon run" "signal=docked-lower mode=dual override=dual" "$(status)"

# ...but a real dock change clears it.
set_signal 1
daemon_once
check_eq "dock change clears override" "signal=docked-upper mode=laptop override=auto" "$(status)"

# --- mode actions ----------------------------------------------------------
# set_mode only records the request while the daemon is active; the daemon is
# the single applier (no concurrent duplicate apply).
: > "$LOG"
set_signal 2
"$YB_MODE" laptop >/dev/null
check_not_contains "set_mode defers applying to the daemon" 'swaybg -o eDP-2'
check_not_contains "set_mode does not open the pad" 'yb-touchpad window'
daemon_once
check_contains "daemon applies after set_mode" 'swaybg -o eDP-2'

: > "$LOG"
set_signal 2
mode_apply laptop
check_contains "laptop sets top-only rules" 'for i=1,20 do hl.workspace_rule'
check_contains "laptop blacks eDP-2" 'swaybg -o eDP-2'
check_contains "laptop uses a black layer" '#000000'
check_contains "laptop spawns swaybg via Hyprland" 'hl.exec_cmd([[swaybg -o eDP-2'
check_contains "laptop locks rotation" 'systemctl --user stop hypr-iio-rotate.service'
check_contains "laptop hides bottom bar" 'pkill -f waybar -c .*config-hypr-bottom'
check_contains "laptop puts pad on upper free half" 'yb-touchpad window 900 1366 --size 1760x433'
check_contains "laptop opens the pad via Hyprland" 'hl.exec_cmd([[yb-touchpad window 900 1366'
check_not_contains "laptop does not launch wvkbd" 'wvkbd-mobintl -H'
check_contains "laptop anchors a placeholder workspace on eDP-2" 'focus({ workspace = "name:yb-pad" })'
check_contains "laptop merges occupied bottom workspaces" 'workspace.move({ workspace = 1, monitor = "eDP-1" })'
check_contains "laptop merges empty bottom workspaces" 'workspace.move({ workspace = 2, monitor = "eDP-1" })'
check_not_contains "laptop leaves the placeholder workspace alone" 'workspace.move({ workspace = -1337'
check_contains "laptop returns focus to the top screen" 'focus({ monitor = "eDP-1" })'
check_contains "laptop rescues windows from the bottom screen" 'window.move({ monitor = "eDP-1", window = "0xabc" })'

# A shown special workspace is not covered by the monitor-bound workspace
# rules; it must follow the other bottom-screen content to eDP-1.
set_bottom_special 'special:special'
: > "$LOG"
mode_apply laptop
check_contains "laptop moves a shown bottom special workspace to the top" 'workspace.move({ workspace = "special:special", monitor = "eDP-1" })'
set_bottom_special ''

: > "$LOG"
mode_apply laptop
check_not_contains "laptop leaves an empty special workspace alone" 'workspace.move({ workspace = "special:special"'

: > "$LOG"
set_signal 1
mode_apply laptop
check_contains "laptop puts pad on lower free half" 'yb-touchpad window 900 2018 --size 1760x433'

: > "$LOG"
set_bottom_transform 1
mode_apply laptop
check_contains "laptop pad follows a 90-degree eDP-2 transform" 'yb-touchpad window 562 2552 --size 1085x716'
set_bottom_transform 0

: > "$LOG"
mode_apply virtual-laptop
check_contains "virtual-laptop launches keyboard" 'wvkbd-mobintl -H 652 -L 652'
check_contains "virtual-laptop starts keyboard via Hyprland" 'hl.exec_cmd([[/'
check_contains "virtual-laptop locks rotation" 'systemctl --user stop hypr-iio-rotate.service'
check_contains "virtual-laptop hides bottom bar" 'pkill -f waybar -c .*config-hypr-bottom'
check_contains "virtual-laptop puts pad below keyboard" 'yb-touchpad window 900 2018 --size 1760x433'

set_bottom_active -1337 yb-pad
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
: > "$LOG"
mode_apply dual
check_contains "dual restores bottom rules" 'for i=1,10 do hl.workspace_rule'
check_contains "dual restores top rules" 'for i=11,20 do hl.workspace_rule'
check_contains "dual returns bottom-bank windows to eDP-2" 'workspace.move({ workspace = 3, monitor = "eDP-2" })'
check_contains "dual returns empty bottom-bank workspaces too" 'workspace.move({ workspace = 4, monitor = "eDP-2" })'
check_contains "dual reactivates a real bottom workspace" 'focus({ workspace = 1 })'
check_contains "dual releases rotation" 'systemctl --user start hypr-iio-rotate.service'
check_contains "dual removes black layer" 'pkill -f swaybg -o eDP-2'
check_contains "dual restores bottom bar" 'config-hypr-bottom'
check_contains "dual starts bottom bar via Hyprland" 'hl.exec_cmd([[waybar -c '
check_not_contains "dual does not launch wvkbd" 'wvkbd-mobintl -H'
set_bottom_active 10 10

: > "$LOG"
export YB_TEST_QS=1
mode_apply dual
unset YB_TEST_QS
check_not_contains "dual leaves the bottom bar to the Quickshell shell" 'config-hypr-bottom'

# --- layout command --------------------------------------------------------
set_signal 2
"$YB_MODE" auto >/dev/null
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
set_bottom_special 'special:special'
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "layout reapplies the current mode's rules" 'for i=1,20 do hl.workspace_rule'
check_contains "layout merges workspaces in laptop mode" 'workspace.move({ workspace = 1, monitor = "eDP-1" })'
check_contains "layout moves a shown bottom special workspace to the top" 'workspace.move({ workspace = "special:special", monitor = "eDP-1" })'
set_bottom_special ''
check_not_contains "layout does not respawn the pad" 'yb-touchpad window'
check_not_contains "layout does not black the screen again" 'swaybg -o eDP-2'

# Manual layout escapes the black pad if focus starts there.
cp "$STATE/monitors.json" "$STATE/monitors.focus-test.json"
jq 'map(if .name == "eDP-1" then .focused = false
     elif .name == "eDP-2" then .focused = true else . end)' \
  "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
  mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
set_bottom_active 10 10
set_signal 2
"$YB_MODE" auto >/dev/null
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "layout escapes the black pad" 'focus({ monitor = "eDP-1" })'
mv "$STATE/monitors.focus-test.json" "$STATE/monitors.json"

# --- daemon keeps laptop workspaces merged ---------------------------------
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
: > "$LOG"
YB_MODE_POLL_SECONDS=0.05 "$YB_MODE" daemon >/dev/null &
DAEMON_PID=$!
wait_for_log 'for i=1,20 do hl.workspace_rule'
: > "$LOG"
# A special workspace shown on eDP-2 after the daemon already applied the
# mode must be picked up by the steady-state enforcement as well.
set_bottom_special 'special:demo'
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":7,"name":"7","monitor":"eDP-2","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
if wait_for_log 'for i=1,20 do hl.workspace_rule' &&
  wait_for_log 'workspace.move({ workspace = 7, monitor = "eDP-1" })' &&
  wait_for_log 'workspace.move({ workspace = "special:demo", monitor = "eDP-1" })'; then
  printf 'PASS daemon heals workspace rules, empty bottom workspaces and specials\n'
else
  printf 'FAIL daemon heals workspace rules, empty bottom workspaces and specials\n'
  FAIL=1
fi
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
set_bottom_special ''
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-2","windows":1},
  {"id":2,"name":"2","monitor":"eDP-2","windows":0},
  {"id":3,"name":"3","monitor":"eDP-1","windows":1},
  {"id":4,"name":"4","monitor":"eDP-1","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON

# --- eDP-2 disappearing closes a stale pad --------------------------------
cp "$STATE/monitors.json" "$STATE/monitors.both.json"
set_signal 1
"$YB_MODE" laptop >/dev/null
: > "$LOG"
YB_MODE_POLL_SECONDS=0.05 "$YB_MODE" daemon >/dev/null &
DAEMON_PID=$!
wait_for_log 'for i=1,20 do hl.workspace_rule'
# Simulate a pad window that was opened while eDP-2 was still present.
"$SHIM/yb-touchpad" window 900 1366 --size 1760x433 &
PAD_PID=$!
for _ in {1..100}; do [ -r "$RUN/yb-touchpad/pid" ] && break; sleep 0.02; done
jq 'map(select(.name != "eDP-2"))' "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
  mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
for _ in {1..100}; do kill -0 "$PAD_PID" 2>/dev/null || break; sleep 0.02; done
if kill -0 "$PAD_PID" 2>/dev/null; then
  printf 'FAIL daemon closes the pad when eDP-2 disappears\n'
  FAIL=1
else
  printf 'PASS daemon closes the pad when eDP-2 disappears\n'
fi
kill "$PAD_PID" 2>/dev/null || true
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
cp "$STATE/monitors.both.json" "$STATE/monitors.json"

# --- XREAL workspace bank (1-10 on the glasses) ---------------------------
# Laptop + glasses, eDP-2 disabled: the 1-10 bank belongs to DP-4.
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","x":0,"y":0,
   "width":2880,"height":1800,"scale":1.6,"focused":true,
   "activeWorkspace":{"id":12,"name":"12"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro","serial":"TESTSERIAL","x":-60,"y":-1080,
   "width":1920,"height":1080,"scale":1,"refreshRate":90.0,"focused":false,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-1","windows":1},
  {"id":2,"name":"2","monitor":"eDP-1","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":12,"name":"12","monitor":"eDP-1","windows":1},
  {"id":21,"name":"21","monitor":"DP-4","windows":1}
]
JSON
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
set_signal 1
"$YB_MODE" auto >/dev/null
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "xreal laptop puts 1-10 on DP-4" 'for i=1,10 do hl.workspace_rule({ workspace = tostring(i), monitor = "DP-4" })'
check_contains "xreal laptop keeps 11-20 on eDP-1" 'for i=11,20 do hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-1" })'
check_contains "xreal laptop moves workspace 1" 'workspace.move({ workspace = 1, monitor = "DP-4" })'
check_contains "xreal laptop moves workspace 2" 'workspace.move({ workspace = 2, monitor = "DP-4" })'
check_not_contains "xreal laptop leaves workspace 11 on eDP-1" 'workspace.move({ workspace = 11, monitor = "DP-4" })'

# Unplug: the 1-10 bank returns to eDP-1.
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","x":0,"y":0,
   "width":2880,"height":1800,"scale":1.6,"focused":true,
   "activeWorkspace":{"id":12,"name":"12"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"DP-4","windows":1},
  {"id":2,"name":"2","monitor":"DP-4","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":12,"name":"12","monitor":"eDP-1","windows":1}
]
JSON
set_xreal_rules
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "xreal disconnect restores all top rules" 'for i=1,20 do hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-1" })'
check_contains "xreal disconnect returns workspace 1" 'workspace.move({ workspace = 1, monitor = "eDP-1" })'
check_contains "xreal disconnect returns workspace 2" 'workspace.move({ workspace = 2, monitor = "eDP-1" })'

# Dual screens: eDP-2 keeps 1-10; the glasses do not steal the bank.
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
add_xreal
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-1","windows":1},
  {"id":2,"name":"2","monitor":"eDP-1","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":21,"name":"21","monitor":"DP-4","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
set_signal 0
"$YB_MODE" auto >/dev/null
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "dual keeps 1-10 on eDP-2" 'for i=1,10 do hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-2" })'
check_not_contains "dual does not give 1-10 rules to DP-4" 'for i=1,10 do hl.workspace_rule({ workspace = tostring(i), monitor = "DP-4" })'
check_not_contains "dual does not move 1-10 to DP-4" 'workspace.move({ workspace = 1, monitor = "DP-4" })'
check_contains "dual moves workspace 1 to eDP-2" 'workspace.move({ workspace = 1, monitor = "eDP-2" })'

# Laptop + glasses + eDP-2 pad: the pad is anchored, its numeric workspaces
# follow the bank, and focus returns to the top screen.
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
add_xreal
set_bottom_active 10 10
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-2","windows":1},
  {"id":2,"name":"2","monitor":"eDP-1","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
set_signal 1
"$YB_MODE" auto >/dev/null
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "xreal pad keeps 1-10 on DP-4" 'for i=1,10 do hl.workspace_rule({ workspace = tostring(i), monitor = "DP-4" })'
check_contains "xreal pad moves a stranded workspace to DP-4" 'workspace.move({ workspace = 1, monitor = "DP-4" })'
check_contains "xreal pad moves top workspace 2 to DP-4" 'workspace.move({ workspace = 2, monitor = "DP-4" })'
check_contains "xreal pad anchors yb-pad" 'focus({ workspace = "name:yb-pad" })'
check_not_contains "xreal pad leaves the pad workspace alone" 'workspace.move({ workspace = -1337'
last_focus=$(grep -o 'focus({ monitor = "[^"]*" })' "$LOG" | tail -n1)
check_eq "xreal pad returns focus to eDP-1" 'focus({ monitor = "eDP-1" })' "$last_focus"

# Steady state: once the bank is applied, another layout emits no rule or
# workspace move. This pins the no-churn behavior the daemon relies on.
set_xreal_rules
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"DP-4","windows":1},
  {"id":2,"name":"2","monitor":"DP-4","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_not_contains "xreal steady state does not reapply rules" 'workspace_rule'
check_not_contains "xreal steady state does not move workspaces" 'workspace.move'

# Position: a glasses output that defaults to the right is lifted above.
# (monitors.json is monitors.both.json + DP-4 from the pad scenario.)
set_signal 1
"$YB_MODE" auto >/dev/null
set_xreal_y 0
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "xreal position lifts the glasses above" 'position="auto-center-up"'
check_contains "xreal position preserves the mode" 'mode="1920x1080@90"'
check_contains "xreal position preserves the scale" 'scale=1, transform=0})'
# A connector rule would stay behind for whatever is plugged into that port
# next; match the glasses by description, like the glasses-mode host rules.
check_contains "xreal position targets the glasses by description" 'output="desc:Nreal XREAL One Pro"'
check_not_contains "xreal position does not pin the connector" 'output="DP-4"'
set_xreal_y -1080
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_not_contains "xreal position leaves an above-screen alone" 'position="auto-center-up"'

# Hotplug: the daemon hands the bank over and takes it back.
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","x":0,"y":0,
   "width":2880,"height":1800,"scale":1.6,"focused":true,
   "activeWorkspace":{"id":12,"name":"12"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-1","windows":1},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1}
]
JSON
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
set_signal 1
"$YB_MODE" auto >/dev/null
: > "$LOG"
YB_MODE_POLL_SECONDS=0.05 "$YB_MODE" daemon >/dev/null &
DAEMON_PID=$!
wait_for_log 'for i=1,20 do hl.workspace_rule'
: > "$LOG"
add_xreal
if wait_for_log 'workspace.move({ workspace = 1, monitor = "DP-4" })' &&
  wait_for_log 'for i=1,10 do hl.workspace_rule({ workspace = tostring(i), monitor = "DP-4" })'; then
  printf 'PASS daemon hands the bank to the glasses on hotplug\n'
else
  printf 'FAIL daemon hands the bank to the glasses on hotplug\n'
  FAIL=1
fi
# The real Hyprland rules and workspaces now match the glasses; the test
# fixture does not update itself, so simulate the applied state before
# unplugging.
set_xreal_rules
jq 'map(if .id == 1 then .monitor = "DP-4" else . end)' \
  "$STATE/workspaces.json" > "$STATE/workspaces.tmp.json" &&
  mv "$STATE/workspaces.tmp.json" "$STATE/workspaces.json"
: > "$LOG"
remove_xreal
if wait_for_log 'for i=1,20 do hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-1" })' &&
  wait_for_log 'workspace.move({ workspace = 1, monitor = "eDP-1" })'; then
  printf 'PASS daemon returns the bank when the glasses disappear\n'
else
  printf 'FAIL daemon returns the bank when the glasses disappear\n'
  FAIL=1
fi
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
cp "$STATE/monitors.both.json" "$STATE/monitors.json"

# External-only profile: eDP-1/eDP-2 are disabled and the dock owns the
# workspaces. They are not ours to move to a disabled eDP-1.
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"DP-1","description":"Dell U2720Q","x":0,"y":0,
   "width":3840,"height":2160,"scale":2,"refreshRate":60.0,"focused":true,
   "activeWorkspace":{"id":1,"name":"1"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"DP-1","windows":1},
  {"id":2,"name":"2","monitor":"DP-1","windows":0},
  {"id":11,"name":"11","monitor":"DP-1","windows":1},
  {"id":12,"name":"12","monitor":"DP-1","windows":0}
]
JSON
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
set_signal 1
"$YB_MODE" auto >/dev/null
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_not_contains "external-only does not move dock workspaces" 'workspace.move'
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-2","windows":1},
  {"id":2,"name":"2","monitor":"eDP-2","windows":0},
  {"id":3,"name":"3","monitor":"eDP-1","windows":1},
  {"id":4,"name":"4","monitor":"eDP-1","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"

# --- XREAL: laptop -> dual pulls 1-10 back from the glasses ----------------
# 1-10 still live on DP-4 and eDP-2 shows the pad placeholder. Dual mode must
# move them to eDP-2 instead of looping on focus({ workspace = 1 }).
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
add_xreal
set_bottom_active -1337 yb-pad
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"DP-4","windows":1},
  {"id":2,"name":"2","monitor":"DP-4","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
set_xreal_rules
set_signal 0
"$YB_MODE" auto >/dev/null
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "laptop->dual gives 1-10 rules back to eDP-2" 'for i=1,10 do hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-2" })'
check_contains "laptop->dual moves workspace 1 off the glasses" 'workspace.move({ workspace = 1, monitor = "eDP-2" })'
check_contains "laptop->dual moves workspace 2 off the glasses" 'workspace.move({ workspace = 2, monitor = "eDP-2" })'
# Applied state: the next poll must be quiet (no focus ping-pong).
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
jq 'map(if .id == 1 or .id == 2 then .monitor = "eDP-2" else . end)' \
  "$STATE/workspaces.json" > "$STATE/workspaces.tmp.json" &&
  mv "$STATE/workspaces.tmp.json" "$STATE/workspaces.json"
set_bottom_active 1 1
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_not_contains "dual steady state with glasses does not move workspaces" 'workspace.move'
check_not_contains "dual steady state with glasses does not refocus workspace 1" 'focus({ workspace = 1 })'

# --- XREAL: realistic unplug forgets the connector -------------------------
# Hyprland has already moved the glasses' workspaces to eDP-1 when the output
# disappears, so nothing is rescued; the remembered name must still go, or a
# later non-XREAL monitor on the same connector loses its workspaces.
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","x":0,"y":0,
   "width":2880,"height":1800,"scale":1.6,"focused":true,
   "activeWorkspace":{"id":12,"name":"12"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
add_xreal
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"DP-4","windows":1},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1}
]
JSON
set_xreal_rules
set_signal 1
"$YB_MODE" auto >/dev/null
"$YB_MODE" layout >/dev/null
check_eq "glasses connector is remembered" "DP-4" "$(cat "$RUN/xreal-monitor" 2>/dev/null)"
remove_xreal
jq 'map(if .id == 1 then .monitor = "eDP-1" else . end)' \
  "$STATE/workspaces.json" > "$STATE/workspaces.tmp.json" &&
  mv "$STATE/workspaces.tmp.json" "$STATE/workspaces.json"
"$YB_MODE" layout >/dev/null
if [ -e "$RUN/xreal-monitor" ]; then
  printf 'FAIL realistic unplug forgets the glasses connector\n'
  FAIL=1
else
  printf 'PASS realistic unplug forgets the glasses connector\n'
fi
# A plain monitor on the same connector keeps its workspaces.
jq '. + [{"id":3,"name":"DP-4","description":"Dell U2720Q",
  "x":2880,"y":0,"width":3840,"height":2160,"scale":2,"refreshRate":60.0,
  "focused":false,"activeWorkspace":{"id":3,"name":"3"},
  "specialWorkspace":{"address":"","type":"","name":""}}]' \
  "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
  mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
jq '. + [{"id":3,"name":"3","monitor":"DP-4","windows":1}]' \
  "$STATE/workspaces.json" > "$STATE/workspaces.tmp.json" &&
  mv "$STATE/workspaces.tmp.json" "$STATE/workspaces.json"
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_not_contains "plain monitor on the old glasses connector keeps workspace 3" 'workspace = 3,'
# Stale name pointing at a non-XREAL monitor is dropped too.
printf 'DP-4\n' > "$RUN/xreal-monitor"
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_not_contains "stale glasses name does not grab a plain monitor" 'workspace = 3,'
if [ -e "$RUN/xreal-monitor" ]; then
  printf 'FAIL stale glasses name on a plain monitor is forgotten\n'
  FAIL=1
else
  printf 'PASS stale glasses name on a plain monitor is forgotten\n'
fi

# --- Laptop: a 21+ workspace on the pad screen -----------------------------
# 1-20 are bound to eDP-1, so a re-enabled eDP-2 gets workspace 21. The pad
# is anchored again and 21 goes to the top screen.
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
set_bottom_active 21 21
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-1","windows":1},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":21,"name":"21","monitor":"eDP-2","windows":0},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-1","windows":0}
]
JSON
cp "$STATE/workspacerules.top.json" "$STATE/workspacerules.json"
set_signal 1
"$YB_MODE" auto >/dev/null
: > "$LOG"
"$YB_MODE" layout >/dev/null
check_contains "laptop moves the pad workspace back to eDP-2" 'workspace.move({ workspace = -1337, monitor = "eDP-2" })'
check_contains "laptop anchors yb-pad over workspace 21" 'focus({ workspace = "name:yb-pad" })'
check_contains "laptop moves workspace 21 to eDP-1" 'workspace.move({ workspace = 21, monitor = "eDP-1" })'
last_focus=$(grep -o 'focus({ monitor = "[^"]*" })' "$LOG" | tail -n1)
check_eq "laptop 21+ rescue returns focus to eDP-1" 'focus({ monitor = "eDP-1" })' "$last_focus"

cp "$STATE/monitors.both.json" "$STATE/monitors.json"
cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-2","windows":1},
  {"id":2,"name":"2","monitor":"eDP-2","windows":0},
  {"id":3,"name":"3","monitor":"eDP-1","windows":1},
  {"id":4,"name":"4","monitor":"eDP-1","windows":0},
  {"id":11,"name":"11","monitor":"eDP-1","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
rm -f "$RUN/xreal-monitor"

# --- SUPER+M cycle ---------------------------------------------------------
set_signal 0
"$YB_MODE" auto >/dev/null
"$YB_MODE" cycle >/dev/null
check_eq "cycle detached to virtual" "signal=detached mode=virtual-laptop override=virtual-laptop" "$(status)"
"$YB_MODE" cycle >/dev/null
check_eq "cycle back to dual" "signal=detached mode=dual override=dual" "$(status)"
set_signal 2
before=$(status)
"$YB_MODE" cycle >/dev/null
check_eq "cycle ignored while docked" "$before" "$(status)"

# --- spawn fallback when Hyprland exec is unavailable ----------------------
: > "$LOG"
export YB_TEST_HYPRCTL_EVAL_FAIL=1
mode_apply laptop
unset YB_TEST_HYPRCTL_EVAL_FAIL
check_contains "fallback spawns swaybg directly" 'nohup swaybg -o eDP-2'
check_contains "fallback opens the pad directly" 'nohup yb-touchpad window 900 1366'

# --- invalid mode is rejected ---------------------------------------------
set_signal 2
before=$(status)
if "$YB_MODE" nonsense >/dev/null 2>&1; then
  printf 'FAIL invalid mode should fail\n'
  FAIL=1
else
  printf 'PASS invalid mode fails\n'
fi
check_eq "invalid mode leaves state alone" "$before" "$(status)"

# --- backpack overlay: lid closed + XREAL -----------------------------------
backpack_monitors_both() {
  cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","make":"BOE","model":"NB140B9M-A62",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.00000,"scale":1.6,"transform":0,
   "disabled":false,"focused":true,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":1,"name":"eDP-2","description":"BOE NB140B9M-A63","make":"BOE","model":"NB140B9M-A63",
   "x":0,"y":1130,"width":2880,"height":1800,"refreshRate":120.00000,"scale":1.6,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":10,"name":"10"},
   "specialWorkspace":{"address":"special:demo","type":"special","name":"special:demo"}},
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":1800,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
}
backpack_workspaces_initial() {
  cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"eDP-2","windows":1},
  {"id":2,"name":"2","monitor":"eDP-1","windows":0},
  {"id":3,"name":"3","monitor":"eDP-1","windows":1},
  {"id":21,"name":"21","monitor":"DP-4","windows":1},
  {"id":-1337,"name":"yb-pad","monitor":"eDP-2","windows":0}
]
JSON
}
backpack_reset() {
  set_lid closed
  printf '0\n' > "$SIGNAL"
  printf 'auto\n' > "$RUN/override"
  rm -f "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/backpack-monitors.json.tmp" "$RUN/xreal-monitor"
  backpack_monitors_both
  backpack_workspaces_initial
  cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
}
backpack_disabled_fixture() {
  cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","make":"BOE","model":"NB140B9M-A62",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.00000,"scale":1.6,"transform":0,
   "disabled":true,"focused":false,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":1,"name":"eDP-2","description":"BOE NB140B9M-A63","make":"BOE","model":"NB140B9M-A63",
   "x":0,"y":1130,"width":2880,"height":1800,"refreshRate":120.00000,"scale":1.6,"transform":0,
   "disabled":true,"focused":false,
   "activeWorkspace":{"id":10,"name":"10"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":0,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":true,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
  jq 'map(if (.workspaceString | test("^([1-9]|1[0-9]|20)$")) then .monitor = "DP-4" else . end)' \
    "$STATE/workspacerules.dual.json" > "$STATE/workspacerules.json"
  cat > "$STATE/workspaces.json" <<'JSON'
[
  {"id":1,"name":"1","monitor":"DP-4","windows":1},
  {"id":2,"name":"2","monitor":"DP-4","windows":0},
  {"id":3,"name":"3","monitor":"DP-4","windows":1},
  {"id":21,"name":"21","monitor":"DP-4","windows":1}
]
JSON
}

backpack_reset
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 daemon_once
check_eq "backpack marker exists" "yes" "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_eq "backpack snapshot saves both internals" "eDP-1,eDP-2" \
  "$(jq -r '[.[].name] | join(",")' "$RUN/backpack-monitors.json" 2>/dev/null)"
check_contains "backpack disables eDP-1" 'hl.monitor({output="eDP-1",disabled=true})'
check_contains "backpack disables eDP-2" 'hl.monitor({output="eDP-2",disabled=true})'
check_contains "backpack assigns rules 1-20 to XREAL" \
  'for i=1,20 do hl.workspace_rule({ workspace = tostring(i), monitor = "DP-4" }) end'
check_contains "backpack moves workspace 1 to XREAL" \
  'workspace.move({ workspace = 1, monitor = "DP-4" })'
check_contains "backpack moves workspace 2 to XREAL" \
  'workspace.move({ workspace = 2, monitor = "DP-4" })'
check_contains "backpack moves workspace 3 to XREAL" \
  'workspace.move({ workspace = 3, monitor = "DP-4" })'
check_contains "backpack moves shown special workspace to XREAL" \
  'workspace.move({ workspace = "special:demo", monitor = "DP-4" })'
check_contains "backpack stops virtual keyboard" 'pkill -x wvkbd-mobintl'
check_contains "backpack repositions XREAL to origin" \
  'hl.monitor({output="desc:Nreal XREAL One Pro", mode="1920x1080@90", position="0x0", scale=1, transform=0})'
check_contains "backpack focuses XREAL" \
  'focus({ monitor = "DP-4" })'
check_eq "status reports backpack active" \
  "signal=detached mode=dual override=auto backpack=active" "$(status)"

# Steady state / daemon restart with internals already disabled: no churn and
# the saved snapshot must not be overwritten.
backpack_disabled_fixture
: > "$LOG"
daemon_once
check_eq "restart keeps saved internal snapshot" "eDP-1,eDP-2" \
  "$(jq -r '[.[].name] | join(",")' "$RUN/backpack-monitors.json" 2>/dev/null)"
check_not_contains "steady backpack does not re-disable internals" 'disabled=true'
check_not_contains "steady backpack does not move workspaces" 'workspace.move'
check_not_contains "steady backpack does not reapply rules" 'workspace_rule'
check_not_contains "steady backpack does not reposition XREAL" 'position="0x0"'
check_not_contains "steady backpack does not refocus XREAL" 'focus({ monitor = "DP-4" })'

# Lid closed + XREAL removed: stay held with internals disabled (no restore).
cat > "$STATE/monitors.json" <<'JSON'
[]
JSON
cat > "$STATE/workspaces.json" <<'JSON'
[]
JSON
: > "$LOG"
daemon_once
check_eq "backpack stays latched after XREAL detach" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_not_contains "detach with lid closed does not restore internals" 'disabled=false'
check_eq "status still reports backpack while latched" \
  "signal=detached mode=dual override=auto backpack=active" "$(status)"

# Lid open: restore both saved monitors and return to normal dual layout.
set_lid open
backpack_monitors_both
backpack_workspaces_initial
backpack_disabled_fixture
# The fixture is the post-entry layout; restore both internal outputs before
# the next daemon pass, simulating Hyprland's async monitor re-creation.
backpack_monitors_both
set_lid open
: > "$LOG"
daemon_once
check_contains "lid open restores eDP-1 config" \
  'hl.monitor({output="eDP-1",mode="2880x1800@120",position="0x0",scale=1.6,transform=0,disabled=false})'
check_contains "lid open restores eDP-2 config" \
  'hl.monitor({output="eDP-2",mode="2880x1800@120",position="0x1130",scale=1.6,transform=0,disabled=false})'
check_eq "lid open clears backpack marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "lid open clears backpack snapshot" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_eq "status clears backpack after lid open" \
  "signal=detached mode=dual override=auto" "$(status)"
check_contains "lid open restores dual bottom rules" \
  'for i=1,10 do hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-2" })'
check_contains "lid open restores dual top rules" \
  'for i=11,20 do hl.workspace_rule({ workspace = tostring(i), monitor = "eDP-1" })'

# Single-bottom saved layout: eDP-1 was disabled before backpack and must not
# be saved, disabled, or re-enabled.
set_lid closed
printf '0\n' > "$SIGNAL"
printf 'auto\n' > "$RUN/override"
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json"
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","make":"BOE","model":"NB140B9M-A62",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.00000,"scale":1.6,"transform":0,
   "disabled":true,"focused":false,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":1,"name":"eDP-2","description":"BOE NB140B9M-A63","make":"BOE","model":"NB140B9M-A63",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.00000,"scale":1.6,"transform":0,
   "disabled":false,"focused":true,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":1800,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
backpack_workspaces_initial
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 daemon_once
check_eq "single-bottom snapshot records disabled eDP-1 and active eDP-2" \
  "eDP-1:true,eDP-2:false" \
  "$(jq -r '[.[] | "\(.name):\(.disabled)"] | join(",")' "$RUN/backpack-monitors.json" 2>/dev/null)"
check_contains "single-bottom disables eDP-2" 'hl.monitor({output="eDP-2",disabled=true})'
check_not_contains "single-bottom does not touch disabled eDP-1" 'output="eDP-1"'

set_lid open
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 daemon_once
check_contains "single-bottom restores eDP-2" \
  'hl.monitor({output="eDP-2",mode="2880x1800@120",position="0x0",scale=1.6,transform=0,disabled=false})'
check_not_contains "single-bottom does not enable eDP-1" 'output="eDP-1"'
check_eq "single-bottom clears backpack marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"

# Failed restore keeps marker/snapshot and retries until monitors return.
backpack_reset
daemon_once
backpack_disabled_fixture
set_lid open
: > "$LOG"
daemon_once
check_eq "failed restore keeps snapshot for retry" "yes" \
  "$([ -f "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_eq "failed restore keeps marker for retry" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_contains "failed restore still issues restore rules" \
  'hl.monitor({output="eDP-2",mode="2880x1800@120",position="0x1130",scale=1.6,transform=0,disabled=false})'
backpack_monitors_both
: > "$LOG"
daemon_once
check_eq "retry clears marker after monitors return" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "retry clears snapshot after monitors return" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"

# Leave the suite in the normal lid-open state.
set_lid open
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json"
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"

# --- sleep hooks, failure recovery, reconnect, reapply ---------------------
# prepare-sleep snapshots and disables internal outputs even with no glasses.
set_lid closed
printf '0\n' > "$SIGNAL"
printf 'auto\n' > "$RUN/override"
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"
FIXTURE_FAIL="$WORK/fail-eval-patterns"
export YB_TEST_HYPRCTL_FAIL_FILE="$FIXTURE_FAIL"
backpack_monitors_both
# Remove XREAL so this models lid-close sleep with no glasses attached.
jq 'map(select(.name != "DP-4"))' "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
  mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
backpack_workspaces_initial
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" prepare-sleep >/dev/null 2>&1
check_eq "prepare-sleep arms marker with no glasses" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_eq "prepare-sleep snapshots both internals" "eDP-1,eDP-2" \
  "$(jq -r '[.[].name] | join(",")' "$RUN/backpack-monitors.json" 2>/dev/null)"
check_contains "prepare-sleep disables eDP-1" 'hl.monitor({output="eDP-1",disabled=true})'
check_contains "prepare-sleep disables eDP-2" 'hl.monitor({output="eDP-2",disabled=true})'
check_not_contains "prepare-sleep does not touch DPMS" 'dpms'
check_not_contains "prepare-sleep has no glasses rules" 'workspace_rule'

# Idempotent second prepare leaves the original snapshot intact.
export YB_TEST_APPLY_MONITOR_EVAL=1
"$YB_MODE" prepare-sleep >/dev/null 2>&1
unset YB_TEST_APPLY_MONITOR_EVAL
cp "$RUN/backpack-monitors.json" "$RUN/backpack-monitors.orig.json"
: > "$LOG"
"$YB_MODE" prepare-sleep >/dev/null 2>&1
check_eq "second prepare preserves snapshot" "same" \
  "$(cmp -s "$RUN/backpack-monitors.json" "$RUN/backpack-monitors.orig.json" && echo same || echo different)"
check_not_contains "second prepare does not re-disable absent internals" 'disabled=true'

# Malformed/partial snapshot must abort before disabling outputs.
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json"
printf '0\n' > "$SIGNAL"
set_lid closed
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","x":0,"y":0,"width":2880,"height":1800,"scale":1.6,"disabled":false,"focused":true,
   "activeWorkspace":{"id":1,"name":"1"},"specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
: > "$LOG"
if "$YB_MODE" prepare-sleep >/dev/null 2>&1; then
  printf 'FAIL malformed snapshot should fail prepare-sleep\n'
  FAIL=1
else
  printf 'PASS malformed snapshot fails prepare-sleep\n'
fi
check_eq "malformed snapshot writes no marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "malformed snapshot writes no saved snapshot" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_not_contains "malformed snapshot does not disable outputs" 'disabled=true'

# Snapshot saved only after valid json; restore transition sets reapply.
set_lid closed
printf '0\n' > "$SIGNAL"
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"
backpack_monitors_both
cp "$STATE/monitors.json" "$STATE/monitors.saved-both.json"
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" prepare-sleep >/dev/null 2>&1
# At this point snapshot has eDP-1/eDP-2. Simulate lid open with monitors restored.
set_lid open
cp "$STATE/monitors.saved-both.json" "$STATE/monitors.json"
: > "$LOG"
"$YB_MODE" resume-sleep >/dev/null 2>&1
check_contains "resume-sleep restores eDP-1" 'hl.monitor({output="eDP-1",mode="2880x1800@120",position="0x0",scale=1.6,transform=0,disabled=false})'
check_contains "resume-sleep restores eDP-2" 'hl.monitor({output="eDP-2",mode="2880x1800@120",position="0x1130",scale=1.6,transform=0,disabled=false})'
check_eq "resume-sleep clears marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "resume-sleep requests base layout reapply" "yes" \
  "$([ -f "$RUN/reapply" ] && echo yes || echo no)"

# Cumulative timeout / failure handling is tested in Task 4 script; here test
# disable failure rollback and partial restore keeps state.
set_lid closed
printf '0\n' > "$SIGNAL"
printf 'auto\n' > "$RUN/override"
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"
backpack_monitors_both
backpack_workspaces_initial
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
printf 'output="eDP-2",disabled=true\n' > "$FIXTURE_FAIL"
export YB_TEST_APPLY_MONITOR_EVAL=1
: > "$LOG"
daemon_once
unset YB_TEST_APPLY_MONITOR_EVAL
check_eq "disable failure rolls back marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_contains "disable failure rolls back eDP-1" 'hl.monitor({output="eDP-1",mode="2880x1800@120",position="0x0",scale=1.6,transform=0,disabled=false})'
check_contains "disable failure rolls back eDP-2" 'hl.monitor({output="eDP-2",mode="2880x1800@120",position="0x1130",scale=1.6,transform=0,disabled=false})'

# Rollback failure (restore also fails) retains marker/snapshot for retry.
: > "$FIXTURE_FAIL"
printf 'output="eDP-2",disabled=true\ndisabled=false\n' > "$FIXTURE_FAIL"
backpack_monitors_both
backpack_workspaces_initial
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
export YB_TEST_APPLY_MONITOR_EVAL=1
: > "$LOG"
daemon_once
unset YB_TEST_APPLY_MONITOR_EVAL
check_eq "failed rollback keeps marker" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_eq "failed rollback keeps snapshot" "eDP-1,eDP-2" \
  "$(jq -r '[.[].name] | join(",")' "$RUN/backpack-monitors.json" 2>/dev/null)"
: > "$FIXTURE_FAIL"

# Restore attribute mismatch keeps state until exact config is back.
set_lid open
backpack_monitors_both
jq 'map(if .name == "eDP-2" then .scale = 1.0 else . end)' \
  "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
  mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
: > "$LOG"
daemon_once
check_eq "mismatched restore keeps marker" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
backpack_monitors_both
: > "$LOG"
daemon_once
check_eq "exact restore clears marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"

# Reconnect of XREAL on another connector reassigns rules/focus.
set_lid closed
printf '0\n' > "$SIGNAL"
printf 'auto\n' > "$RUN/override"
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"
backpack_monitors_both
backpack_workspaces_initial
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
YB_TEST_APPLY_MONITOR_EVAL=1 daemon_once
backpack_disabled_fixture
# Rewrite fixture with the glasses reconnecting on another connector name.
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":2,"name":"DP-2","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":1800,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
: > "$LOG"
daemon_once
check_contains "reconnect assigns rules 1-20 to new connector" \
  'for i=1,20 do hl.workspace_rule({ workspace = tostring(i), monitor = "DP-2" }) end'
check_contains "reconnect focuses new connector" 'focus({ monitor = "DP-2" })'

# Clean up new test state.
set_lid open
unset YB_TEST_HYPRCTL_FAIL_FILE
rm -f "$FIXTURE_FAIL" "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/backpack-monitors.json.tmp" "$RUN/reapply"
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"


# --- review regressions: recovery, locking, failure injection -------------
overlay_reset() {
  set_lid closed
  printf '0\n' > "$SIGNAL"
  printf 'auto\n' > "$RUN/override"
  rm -rf "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/backpack-monitors.json.tmp"* \
    "$RUN/reapply" "$RUN/xreal-monitor" "$RUN/lock-held" "$RUN/release-lock" \
    "$STATE/monitors.after-all" "$STATE/deferred-disables" \
    "$STATE/allow-deferred-disable" "$STATE/monitors.fail" \
    "$STATE/fail-monitors-after-disable" "$STATE/monitors.hang" \
    "$STATE/block-eval.pattern" "$STATE/eval-blocked" "$STATE/eval-release" \
    "$STATE/eval-unblocked" "$STATE/fd-leak"
  backpack_monitors_both
  backpack_workspaces_initial
  cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
}

# Enumeration must explicitly account for both internal outputs before entry.
overlay_reset
printf '[]\n' > "$STATE/monitors.json"
: > "$LOG"
if "$YB_MODE" prepare-sleep >/dev/null 2>&1; then
  printf 'FAIL empty monitor enumeration is rejected\n'
  FAIL=1
else
  printf 'PASS empty monitor enumeration is rejected\n'
fi
check_eq "empty enumeration writes no marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "empty enumeration writes no snapshot" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_not_contains "empty enumeration does not disable outputs" 'disabled=true'

overlay_reset
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":1,"name":"eDP-2","x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.0,
   "scale":1.6,"transform":0,"disabled":false,"focused":true,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":1800,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
: > "$LOG"
if "$YB_MODE" prepare-sleep >/dev/null 2>&1; then
  printf 'FAIL missing internal monitor enumeration is rejected\n'
  FAIL=1
else
  printf 'PASS missing internal monitor enumeration is rejected\n'
fi
check_eq "partial enumeration writes no snapshot" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_not_contains "partial enumeration does not disable outputs" 'disabled=true'

overlay_reset
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":1800,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":true,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
: > "$LOG"
if "$YB_MODE" prepare-sleep >/dev/null 2>&1; then
  printf 'FAIL external-only enumeration is rejected\n'
  FAIL=1
else
  printf 'PASS external-only enumeration is rejected\n'
fi
check_eq "external-only enumeration writes no snapshot" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"

# A monitor that appears after snapshotting but was disabled beforehand is
# returned to its saved disabled state, never restored active on lid open.
overlay_reset
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","make":"BOE","model":"NB140B9M-A62",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.0,"scale":1.6,"transform":0,
   "disabled":true,"focused":false,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":1,"name":"eDP-2","description":"BOE NB140B9M-A63","make":"BOE","model":"NB140B9M-A63",
   "x":0,"y":1130,"width":2880,"height":1800,"refreshRate":120.0,"scale":1.6,"transform":0,
   "disabled":false,"focused":true,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":1800,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
cat > "$STATE/monitors.after-all" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","make":"BOE","model":"NB140B9M-A62",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.0,"scale":1.6,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":1,"name":"eDP-2","description":"BOE NB140B9M-A63","make":"BOE","model":"NB140B9M-A63",
   "x":0,"y":1130,"width":2880,"height":1800,"refreshRate":120.0,"scale":1.6,"transform":0,
   "disabled":false,"focused":true,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":1800,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" prepare-sleep >/dev/null 2>&1
rc=$?
check_eq "appearing monitor entry succeeds" "0" "$rc"
check_eq "appearing monitor keeps source disabled state in snapshot" \
  "eDP-1:true,eDP-2:false" \
  "$(jq -r '[.[] | "\(.name):\(.disabled)"] | join(",")' "$RUN/backpack-monitors.json" 2>/dev/null)"
check_contains "appearing monitor is disabled again" \
  'hl.monitor({output="eDP-1",disabled=true})'
set_lid open
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" resume-sleep >/dev/null 2>&1
rc=$?
check_eq "appearing monitor resume succeeds" "0" "$rc"
check_contains "appearing monitor restores saved active output" \
  'hl.monitor({output="eDP-2",mode="2880x1800@120",position="0x1130",scale=1.6,transform=0,disabled=false})'
check_not_contains "appearing monitor never enables source-disabled output" \
  'hl.monitor({output="eDP-1",mode='
check_eq "appearing monitor leaves source-disabled output disabled" "true" \
  "$(jq -r '.[] | select(.name=="eDP-1") | .disabled' "$STATE/monitors.json" 2>/dev/null)"

# Intentional external-only layout: both internal outputs are explicitly
# disabled in the snapshot and are never enabled on restore.
overlay_reset
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","make":"BOE","model":"NB140B9M-A62",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.0,"scale":1.6,"transform":0,
   "disabled":true,"focused":false,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":1,"name":"eDP-2","description":"BOE NB140B9M-A63","make":"BOE","model":"NB140B9M-A63",
   "x":0,"y":1130,"width":2880,"height":1800,"refreshRate":120.0,"scale":1.6,"transform":0,
   "disabled":true,"focused":false,
   "activeWorkspace":{"id":10,"name":"10"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":3,"name":"DP-1","description":"Dell U2720Q","make":"Dell","model":"U2720Q",
   "x":0,"y":0,"width":3840,"height":2160,"refreshRate":60.0,"scale":2,"transform":0,
   "disabled":false,"focused":true,
   "activeWorkspace":{"id":1,"name":"1"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
: > "$LOG"
daemon_once
check_eq "external-only snapshot records both internals disabled" \
  "eDP-1:true,eDP-2:true" \
  "$(jq -r '[.[] | "\(.name):\(.disabled)"] | join(",")' "$RUN/backpack-monitors.json" 2>/dev/null)"
check_not_contains "external-only entry issues no internal disable" 'disabled=true})'
set_lid open
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" resume-sleep >/dev/null 2>&1
rc=$?
check_eq "external-only restore clears marker" "no" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_eq "external-only restore succeeds" "0" "$rc"
check_not_contains "external-only restore enables no internal" 'disabled=false})'

# A monitor that was disabled in the snapshot but reappears during lid-open
# restoration (e.g. compositor reload) must be disabled again so restoration
# converges instead of leaving the overlay permanently latched.
overlay_reset
cat > "$STATE/monitors.json" <<'JSON'
[
  {"id":0,"name":"eDP-1","description":"BOE NB140B9M-A62","make":"BOE","model":"NB140B9M-A62",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.0,"scale":1.6,"transform":0,
   "disabled":true,"focused":false,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":1,"name":"eDP-2","description":"BOE NB140B9M-A63","make":"BOE","model":"NB140B9M-A63",
   "x":0,"y":0,"width":2880,"height":1800,"refreshRate":120.0,"scale":1.6,"transform":0,
   "disabled":false,"focused":true,
   "activeWorkspace":{"id":11,"name":"11"},
   "specialWorkspace":{"address":"","type":"","name":""}},
  {"id":2,"name":"DP-4","description":"Nreal XREAL One Pro TESTSERIAL","make":"Nreal","model":"XREAL One Pro",
   "x":1800,"y":0,"width":1920,"height":1080,"refreshRate":90.0,"scale":1,"transform":0,
   "disabled":false,"focused":false,
   "activeWorkspace":{"id":21,"name":"21"},
   "specialWorkspace":{"address":"","type":"","name":""}}
]
JSON
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" prepare-sleep >/dev/null 2>&1
jq 'map(if .name == "eDP-1" then .disabled = false else . end)' \
  "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
  mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
set_lid open
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" resume-sleep >/dev/null 2>&1
rc=$?
check_eq "restore with rebound saved-disabled monitor succeeds" "0" "$rc"
check_contains "restore disables rebound saved-disabled monitor" \
  'hl.monitor({output="eDP-1",disabled=true})'
check_contains "restore still restores saved active monitor" \
  'hl.monitor({output="eDP-2",mode="2880x1800@120",position="0x0",scale=1.6,transform=0,disabled=false})'
check_eq "restore after rebound clears marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "restore after rebound clears snapshot" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_eq "rebound disabled monitor ends disabled" "true" \
  "$(jq -r '.[] | select(.name=="eDP-1") | .disabled' "$STATE/monitors.json" 2>/dev/null)"
check_eq "saved active monitor ends enabled" "false" \
  "$(jq -r '.[] | select(.name=="eDP-2") | .disabled' "$STATE/monitors.json" 2>/dev/null)"

# Fault injection: snapshot publish failure aborts before disabling.
overlay_reset
: > "$LOG"
if YB_TEST_APPLY_MONITOR_EVAL=1 YB_TEST_FAIL_MV_TARGET="$RUN/backpack-monitors.json" \
    "$YB_MODE" prepare-sleep >/dev/null 2>&1; then
  printf 'FAIL snapshot rename failure aborts entry\n'
  FAIL=1
else
  printf 'PASS snapshot rename failure aborts entry\n'
fi
check_eq "snapshot rename failure writes no marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "snapshot rename failure writes no snapshot" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_not_contains "snapshot rename failure does not disable" 'disabled=true'

# Fault injection: atomic marker publish failure must leave no marker or
# unreachable snapshot before any output is disabled.
overlay_reset
: > "$LOG"
if YB_TEST_APPLY_MONITOR_EVAL=1 YB_TEST_FAIL_MV_TARGET="$RUN/backpack" \
    "$YB_MODE" prepare-sleep >/dev/null 2>&1; then
  printf 'FAIL marker publish failure aborts entry\n'
  FAIL=1
else
  printf 'PASS marker publish failure aborts entry\n'
fi
check_eq "marker publish failure leaves no marker" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "marker publish failure leaves no temp marker" "no" \
  "$(ls "$RUN"/backpack.tmp.* >/dev/null 2>&1 && echo yes || echo no)"
check_eq "marker publish failure cleans snapshot" "no" \
  "$([ -e "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_not_contains "marker publish failure does not disable" 'disabled=true'

# Fault injection: failed reapply write keeps the recovery marker/snapshot.
overlay_reset
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" prepare-sleep >/dev/null 2>&1
mkdir "$RUN/reapply"
set_lid open
: > "$LOG"
if YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" resume-sleep >/dev/null 2>&1; then
  printf 'FAIL failed reapply write keeps overlay state\n'
  FAIL=1
else
  printf 'PASS failed reapply write keeps overlay state\n'
fi
check_eq "failed reapply keeps marker" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_eq "failed reapply keeps snapshot" "yes" \
  "$([ -f "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
rmdir "$RUN/reapply"
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" resume-sleep >/dev/null 2>&1
rc=$?
check_eq "retry after reapply failure succeeds" "0" "$rc"
check_eq "retry clears marker after reapply recovers" "no" \
  "$([ -e "$RUN/backpack" ] && echo yes || echo no)"
check_eq "retry writes reapply marker" "needs-reapply" \
  "$(cat "$RUN/reapply" 2>/dev/null)"

# Verification failure after a successful disable eval retains snapshot/state.
overlay_reset
: > "$LOG"
if YB_MODE_SHUTDOWN_DEADLINE_MS=80 YB_MODE_SHUTDOWN_SLEEP=0.01 \
    YB_TEST_DEFER_DISABLE=1 YB_TEST_APPLY_MONITOR_EVAL=1 \
    "$YB_MODE" prepare-sleep >/dev/null 2>&1; then
  printf 'FAIL active internals after disable eval fails prepare-sleep\n'
  FAIL=1
else
  printf 'PASS active internals after disable eval fails prepare-sleep\n'
fi
check_eq "unverified shutdown retains marker" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_eq "unverified shutdown retains snapshot" "yes" \
  "$([ -f "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
check_not_contains "unverified shutdown does not roll back" 'disabled=false'

# Delayed disappearance is accepted within the retry deadline.
rm -f "$STATE/deferred-disables" "$STATE/allow-deferred-disable"
: > "$LOG"
( for _ in $(seq 1 100); do
    [ -s "$STATE/deferred-disables" ] && break
    sleep 0.01
  done
  sleep 0.05
  touch "$STATE/allow-deferred-disable" ) &
WATCH_PID=$!
YB_MODE_SHUTDOWN_DEADLINE_MS=500 YB_MODE_SHUTDOWN_SLEEP=0.02 \
  YB_TEST_DEFER_DISABLE=1 YB_TEST_APPLY_MONITOR_EVAL=1 \
  "$YB_MODE" prepare-sleep >/dev/null 2>&1
rc=$?
wait "$WATCH_PID" 2>/dev/null || true
check_eq "delayed internal shutdown verifies within deadline" "0" "$rc"
check_eq "delayed shutdown keeps latched marker" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
rm -f "$STATE/deferred-disables" "$STATE/allow-deferred-disable"

# Failed enumeration during verification retains state.
overlay_reset
touch "$STATE/fail-monitors-after-disable"
: > "$LOG"
if YB_MODE_SHUTDOWN_DEADLINE_MS=60 YB_MODE_SHUTDOWN_SLEEP=0.01 \
    YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" prepare-sleep >/dev/null 2>&1; then
  printf 'FAIL failed shutdown enumeration fails closed\n'
  FAIL=1
else
  printf 'PASS failed shutdown enumeration fails closed\n'
fi
check_eq "failed shutdown enumeration keeps marker" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_eq "failed shutdown enumeration keeps snapshot" "yes" \
  "$([ -f "$RUN/backpack-monitors.json" ] && echo yes || echo no)"
rm -f "$STATE/fail-monitors-after-disable" "$STATE/monitors.fail"
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" prepare-sleep >/dev/null 2>&1
rc=$?
check_eq "shutdown verification retry succeeds after enumeration recovers" "0" "$rc"
check_eq "recovered verification keeps marker latched" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"

# Lock contention: daemon defers layout when overlay lock is busy.
overlay_reset
set_lid open
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"
(
  flock -x 8
  touch "$RUN/lock-held"
  while [ ! -e "$RUN/release-lock" ]; do sleep 0.02; done
) 8>"$RUN/backpack.lock" &
LOCK_PID=$!
for _ in $(seq 1 100); do [ -e "$RUN/lock-held" ] && break; sleep 0.02; done
: > "$LOG"
YB_MODE_LOCK_WAIT=0.1 YB_MODE_ONCE=1 "$YB_MODE" daemon >"$WORK/daemon-busy.out" 2>&1
rc=$?
touch "$RUN/release-lock"
wait "$LOCK_PID" 2>/dev/null || true
check_eq "daemon exits cleanly when overlay lock busy once" "0" "$rc"
if grep -Fq 'overlay state busy' "$WORK/daemon-busy.out"; then
  printf 'PASS blocked daemon logs deferred layout\n'
else
  printf 'FAIL blocked daemon logs deferred layout\n'
  FAIL=1
fi
check_not_contains "blocked daemon does not apply rules" 'workspace_rule'
check_not_contains "blocked daemon does not spawn input" 'yb-touchpad window'
check_not_contains "blocked daemon does not spawn exec commands" 'hl.exec_cmd'
rm -f "$RUN/lock-held" "$RUN/release-lock"

# Daemon waits for lock, then re-reads lid closed instead of applying stale open.
overlay_reset
set_lid open
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"
(
  flock -x 8
  touch "$RUN/lock-held"
  while [ ! -e "$RUN/release-lock" ]; do sleep 0.02; done
) 8>"$RUN/backpack.lock" &
LOCK_PID=$!
for _ in $(seq 1 100); do [ -e "$RUN/lock-held" ] && break; sleep 0.02; done
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 YB_MODE_ONCE=1 YB_MODE_LOCK_WAIT=2 \
  "$YB_MODE" daemon >"$WORK/daemon-reread.out" 2>&1 &
WAIT_DAEMON=$!
sleep 0.1
set_lid closed
touch "$RUN/release-lock"
wait "$WAIT_DAEMON" 2>/dev/null
wait "$LOCK_PID" 2>/dev/null || true
check_eq "waiting daemon re-reads closed lid and latches" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_contains "waiting daemon disables internals after lock" 'disabled=true'
check_not_contains "waiting daemon skips stale-open layout" 'yb-touchpad window'
check_eq "waiting daemon publishes active state" "active" \
  "$(cat "$RUN/backpack-state" 2>/dev/null)"
rm -f "$RUN/lock-held" "$RUN/release-lock"

# Manual layout while latched enforces overlay and does not apply normal layout.
: > "$LOG"
"$YB_MODE" layout >/dev/null 2>&1
rc=$?
check_eq "manual layout while latched succeeds" "0" "$rc"
check_eq "manual layout while latched keeps marker" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_not_contains "manual layout while latched does not create pad" 'yb-touchpad window'
check_contains "manual layout while latched applies overlay rules" 'monitor = "DP-4"'
check_not_contains "manual layout while latched does not apply top-screen rules" 'monitor = "eDP-1"'
set_lid open
YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" resume-sleep >/dev/null 2>&1
rm -f "$RUN/reapply"

# Overlapping daemon apply and CLI prepare-sleep serialize on the overlay lock.
overlay_reset
set_lid open
printf 'virtual-laptop\n' > "$RUN/override"
printf '0\n' > "$SIGNAL"
printf '%s\n' 'hl.exec_cmd([[swaybg -o eDP-2' > "$STATE/block-eval.pattern"
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 YB_MODE_POLL_SECONDS=0.05 YB_MODE_LOCK_WAIT=5 \
  "$YB_MODE" daemon >"$WORK/daemon-cont.out" 2>&1 &
DAEMON_PID=$!
for _ in $(seq 1 150); do [ -e "$STATE/eval-blocked" ] && break; sleep 0.02; done
check_eq "daemon blocks inside normal apply" "yes" \
  "$([ -e "$STATE/eval-blocked" ] && echo yes || echo no)"
set_lid closed
YB_TEST_APPLY_MONITOR_EVAL=1 YB_MODE_LOCK_WAIT=5 \
  "$YB_MODE" prepare-sleep >"$WORK/prep.out" 2>&1 &
PREP_PID=$!
sleep 0.15
check_eq "prepare-sleep waits while daemon owns lock" "no" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
check_not_contains "prepare-sleep does not disable before lock release" 'disabled=true'
touch "$STATE/eval-release"
wait "$PREP_PID" 2>/dev/null
prep_rc=$?
for _ in $(seq 1 150); do [ -f "$RUN/backpack" ] && break; sleep 0.02; done
check_eq "prepare-sleep succeeds after daemon releases lock" "0" "$prep_rc"
check_eq "overlap latches marker after serialized entry" "yes" \
  "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
first_disable=$(grep -n 'disabled=true' "$LOG" | head -n1 | cut -d: -f1)
check_not_contains "overlap executor does not apply normal layout after lock" 'hl.exec_cmd([[wvkbd'
check_eq "no normal input layout appears after overlay entry" "" \
  "$( [ -n "$first_disable" ] && tail -n +"$first_disable" "$LOG" | grep -E 'hl\.exec_cmd\(\[\[(swaybg|wvkbd|yb-touchpad|waybar)|systemctl --user start hypr-iio-rotate' || true)"
rm -f "$STATE/block-eval.pattern" "$STATE/eval-blocked" "$STATE/eval-release" "$STATE/eval-unblocked"
set_lid open
for _ in $(seq 1 150); do [ ! -f "$RUN/backpack" ] && break; sleep 0.02; done
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
rm -f "$RUN/reapply" "$STATE/block-eval.pattern" "$STATE/eval-blocked" "$STATE/eval-release" "$STATE/eval-unblocked"

# Successful rollback in an already-initialized daemon records reapply and
# restarts input components when the lid opens (no permanent stopped inputs).
overlay_reset
set_lid open
printf 'virtual-laptop\n' > "$RUN/override"
printf 'output="eDP-2",disabled=true\n' > "$FIXTURE_FAIL"
export YB_TEST_HYPRCTL_FAIL_FILE="$FIXTURE_FAIL"
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 YB_MODE_POLL_SECONDS=0.05 "$YB_MODE" daemon >"$WORK/daemon-cont.out" 2>&1 &
DAEMON_PID=$!
wait_for_log 'wvkbd-mobintl -H'
set_lid closed
if wait_for_log 'disabled=false'; then
  for _ in $(seq 1 100); do [ ! -f "$RUN/backpack" ] && break; sleep 0.02; done
  check_eq "rollback removes overlay marker" "no" \
    "$([ -f "$RUN/backpack" ] && echo yes || echo no)"
  check_eq "rollback records pending reapply" "yes" \
    "$([ -f "$RUN/reapply" ] && echo yes || echo no)"
  : > "$LOG"
  set_lid open
  if wait_for_log 'wvkbd-mobintl -H' && wait_for_log 'yb-touchpad window'; then
    printf 'PASS rollback in initialized virtual-laptop daemon reapplies inputs on lid open\n'
  else
    printf 'FAIL rollback in initialized virtual-laptop daemon reapplies inputs on lid open\n'
    FAIL=1
  fi
else
  printf 'FAIL rollback in initialized virtual-laptop daemon reaches restore\n'
  FAIL=1
  set_lid open
fi
sleep 0.1
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
: > "$FIXTURE_FAIL"
unset YB_TEST_HYPRCTL_FAIL_FILE
rm -f "$FIXTURE_FAIL" "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"
backpack_monitors_both

# Same rollback/reapply guarantee for an initialized physical laptop mode.
overlay_reset
set_lid open
set_signal 2
printf 'auto\n' > "$RUN/override"
printf 'output="eDP-2",disabled=true\n' > "$FIXTURE_FAIL"
export YB_TEST_HYPRCTL_FAIL_FILE="$FIXTURE_FAIL"
: > "$LOG"
YB_TEST_APPLY_MONITOR_EVAL=1 YB_MODE_POLL_SECONDS=0.05 "$YB_MODE" daemon >"$WORK/daemon-cont.out" 2>&1 &
DAEMON_PID=$!
wait_for_log 'yb-touchpad window'
set_lid closed
if wait_for_log 'disabled=false'; then
  for _ in $(seq 1 100); do [ ! -f "$RUN/backpack" ] && break; sleep 0.02; done
  check_eq "laptop rollback records pending reapply" "yes" \
    "$([ -f "$RUN/reapply" ] && echo yes || echo no)"
  : > "$LOG"
  set_lid open
  if wait_for_log 'yb-touchpad window'; then
    printf 'PASS rollback in initialized laptop daemon reapplies pad on lid open\n'
  else
    printf 'FAIL rollback in initialized laptop daemon reapplies pad on lid open\n'
    FAIL=1
  fi
else
  printf 'FAIL rollback in initialized laptop daemon reaches restore\n'
  FAIL=1
  set_lid open
fi
sleep 0.1
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
: > "$FIXTURE_FAIL"
unset YB_TEST_HYPRCTL_FAIL_FILE
rm -f "$FIXTURE_FAIL" "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"
backpack_monitors_both

# Configured XREAL orientation workaround: transform=2 is applied even when
# the glasses are already positioned above the top screen, and replugged
# glasses are corrected without waiting for the 5 s position tick.
overlay_reset
set_lid open
printf 'auto\n' > "$RUN/override"
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
set_signal 1
add_xreal
set_xreal_y -1080
: > "$LOG"
XREAL_TRANSFORM=2 "$YB_MODE" layout >/dev/null 2>&1
check_contains "configured transform corrects above-screen glasses" \
  'position="-60x-1080"'
check_contains "configured transform is applied in monitor rule" 'transform=2'
jq 'map(if .name == "DP-4" then .transform = 2 else . end)' \
  "$STATE/monitors.json" > "$STATE/monitors.tmp.json" &&
  mv "$STATE/monitors.tmp.json" "$STATE/monitors.json"
: > "$LOG"
XREAL_TRANSFORM=2 "$YB_MODE" layout >/dev/null 2>&1
check_not_contains "configured transform steady state does not reapply" \
  'output="desc:Nreal XREAL One Pro"'

# A replugged XREAL with native transform 0 is corrected on the next poll.
rm -f "$RUN/xreal-monitor"
set_signal 0
printf 'auto\n' > "$RUN/override"
cp "$STATE/monitors.both.json" "$STATE/monitors.json"
: > "$LOG"
XREAL_TRANSFORM=2 YB_MODE_POLL_SECONDS=0.05 "$YB_MODE" daemon >/dev/null 2>&1 &
DAEMON_PID=$!
sleep 0.1
# Hotplug glasses after the daemon is already running.
set_signal 1
: > "$LOG"
add_xreal
set_xreal_y -1080
if wait_for_log 'hl.monitor({output="desc:Nreal XREAL One Pro", mode="1920x1080@90", position="-60x-1080", scale=1, transform=2})'; then
  printf 'PASS daemon corrects replugged XREAL transform on next poll\n'
else
  printf 'FAIL daemon corrects replugged XREAL transform on next poll\n'
  FAIL=1
fi
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
rm -f "$RUN/reapply"

# Backpack mode applies the configured transform while positioning XREAL.
overlay_reset
: > "$LOG"
XREAL_TRANSFORM=2 YB_TEST_APPLY_MONITOR_EVAL=1 daemon_once
check_contains "backpack applies configured XREAL transform" \
  'hl.monitor({output="desc:Nreal XREAL One Pro", mode="1920x1080@90", position="0x0", scale=1, transform=2})'
set_lid open
XREAL_TRANSFORM=2 YB_TEST_APPLY_MONITOR_EVAL=1 "$YB_MODE" resume-sleep >/dev/null 2>&1
rm -rf "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply"

# Status is read-only and does not publish backpack-state.
overlay_reset
rm -f "$RUN/backpack" "$RUN/backpack-state" "$RUN/backpack-monitors.json" "$RUN/reapply"
"$YB_MODE" status >/dev/null
check_eq "status does not create backpack-state" "no" \
  "$([ -e "$RUN/backpack-state" ] && echo yes || echo no)"
printf 'stale\n' > "$RUN/backpack-state"
"$YB_MODE" status >/dev/null
check_eq "status leaves existing backpack-state untouched" "stale" \
  "$(cat "$RUN/backpack-state" 2>/dev/null)"
rm -f "$RUN/backpack-state"

# Fallback long-lived children must not inherit the overlay lock descriptor.
overlay_reset
set_lid open
set_signal 2
printf 'auto\n' > "$RUN/override"
rm -f "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/reapply" "$RUN/backpack-state"
: > "$LOG"
YB_TEST_NOHUP_FD_CHECK=1 YB_TEST_HYPRCTL_EVAL_FAIL=1 YB_MODE_ONCE=1 \
  "$YB_MODE" daemon >/dev/null 2>&1
rc=$?
check_eq "fallback-spawn daemon succeeds" "0" "$rc"
check_contains "fallback spawned a child" 'nohup swaybg -o eDP-2'
check_eq "spawned child does not inherit overlay lock fd" "no" \
  "$([ -e "$STATE/fd-leak" ] && echo yes || echo no)"
if flock -n "$RUN/backpack.lock" true 2>/dev/null; then
  printf 'PASS overlay lock is free while fallback child runs\n'
else
  printf 'FAIL overlay lock is free while fallback child runs\n'
  FAIL=1
fi
sleep 0.25

# Reset the suite's runtime state.
set_lid open
rm -rf "$RUN/backpack" "$RUN/backpack-monitors.json" "$RUN/backpack-monitors.json.tmp"* \
  "$RUN/reapply" "$RUN/xreal-monitor" "$RUN/backpack-state"
unset YB_TEST_HYPRCTL_FAIL_FILE YB_TEST_APPLY_MONITOR_EVAL YB_TEST_DEFER_DISABLE \
  YB_TEST_NOHUP_FD_CHECK YB_TEST_HYPRCTL_EVAL_FAIL
rm -f "$STATE/monitors.after-all" "$STATE/deferred-disables" \
  "$STATE/allow-deferred-disable" "$STATE/monitors.fail" \
  "$STATE/fail-monitors-after-disable" "$STATE/monitors.hang" \
  "$STATE/block-eval.pattern" "$STATE/eval-blocked" "$STATE/eval-release" \
  "$STATE/eval-unblocked" "$STATE/fd-leak" "$RUN/lock-held" "$RUN/release-lock"
backpack_monitors_both
cp "$STATE/workspacerules.dual.json" "$STATE/workspacerules.json"
if [ "$FAIL" -ne 0 ]; then
  echo "yb-mode tests failed"
  exit 1
fi
echo "yb-mode tests passed"
