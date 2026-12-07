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
export STATE LOG
export PATH="$SHIM:$PATH"

mkdir -p "$WORK/wmi/dev1"
SIGNAL="$WORK/wmi/dev1/keyboard_position"

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf 'hyprctl %s\n' "$*" >> "$LOG"
case "${1:-}" in
  instances) echo '[{"instance":"test","wl_socket":"wayland-test"}]' ;;
  monitors) cat "$STATE/monitors.json" ;;
  workspaces) cat "$STATE/workspaces.json" ;;
  workspacerules) cat "$STATE/workspacerules.json" ;;
  clients) cat "$STATE/clients.json" ;;
  eval)
    [ -n "${YB_TEST_HYPRCTL_EVAL_FAIL:-}" ] && exit 1
    echo 'ok'
    ;;
  dispatch) echo 'ok' ;;
  *) echo "unexpected hyprctl: $*" >&2; exit 1 ;;
esac
SH

cat > "$SHIM/nohup" <<'SH'
#!/usr/bin/env bash
printf 'nohup %s\n' "$*" >> "$LOG"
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
check_contains "xreal position preserves the scale" 'scale=1})'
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

if [ "$FAIL" -ne 0 ]; then
  echo "yb-mode tests failed"
  exit 1
fi
echo "yb-mode tests passed"
