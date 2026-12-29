#!/usr/bin/env bash
# Stubbed regression tests for darwin/scripts/xreal-wake-probe.sh.
# Runs against a temp state dir with fake pmset/ioreg/ps/launchctl/helpers.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/xreal-wake-probe-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
STATE_DIR="$WORK/state"
FAKE_BIN="$WORK/fake-bin"
mkdir -p "$SHIM" "$STATE_DIR" "$FAKE_BIN"

export TEST_WORK="$WORK"

cleanup_fixture() {
  if [ -n "${MAIN_PID:-}" ] && jobs -pr | grep -qx "$MAIN_PID"; then
    kill "$MAIN_PID" 2>/dev/null || true
    wait "$MAIN_PID" 2>/dev/null || true
  fi
  if declare -F stop_auth_hold >/dev/null 2>&1; then
    stop_auth_hold >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup_fixture EXIT

cat > "$SHIM/pmset" <<'SH'
#!/bin/bash
if [ "${1:-}" = "-g" ]; then
  if [ -f "$TEST_WORK/pmset_fail_read" ]; then exit 1; fi
  if [ -f "$TEST_WORK/pmset_omit" ]; then
    printf "Now drawing from 'Battery Power'\n"
    exit 0
  fi
  val=$(cat "$TEST_WORK/pmset_value" 2>/dev/null || echo 0)
  echo "SleepDisabled       $val"
  exit 0
fi
if [ "${1:-}" = "-a" ] && [ "${2:-}" = "disablesleep" ]; then
  echo "disablesleep ${3:-}" >> "$TEST_WORK/pmset.log"
  if [ "${3:-}" = "1" ] && [ -f "$TEST_WORK/pmset_fail_set" ]; then exit 1; fi
  if [ "${3:-}" = "0" ] && [ -f "$TEST_WORK/pmset_fail_restore_once" ]; then
    rm -f "$TEST_WORK/pmset_fail_restore_once"
    exit 1
  fi
  if [ "${3:-}" = "0" ] && [ -f "$TEST_WORK/pmset_fail_restore" ]; then exit 1; fi
  rm -f "$TEST_WORK/pmset_omit"
  printf '%s\n' "${3:-}" > "$TEST_WORK/pmset_value"
  exit 0
fi
if [ "${1:-}" = "sleepnow" ]; then
  echo "sleepnow" >> "$TEST_WORK/pmset.log"
  exit 0
fi
echo "unexpected pmset $*" >&2
exit 1
SH

cat > "$SHIM/ioreg" <<'SH'
#!/bin/bash
case "$*" in
  "-p IOUSB -w0 -l")
    if [ -f "$TEST_WORK/usb_fail" ]; then exit 1; fi
    if [ -f "$TEST_WORK/xreal_present" ]; then
      cat <<'EOF'
+-o XREAL@00110000  <class IOUSBHostDevice>
    {
      "USB Vendor Name" = "XREAL";
      "idVendor" = 13080;
      "kUSBProductString" = "XREAL One Pro";
    }
EOF
    fi
    ;;
  "-r -k SinkDeviceOUI -d 1 -w0")
    if [ -f "$TEST_WORK/ext_fail" ]; then exit 1; fi
    n=$(cat "$TEST_WORK/ext_count" 2>/dev/null || echo 0)
    i=1
    while [ "$i" -le "$n" ]; do
      echo "+-o Display$i  <class IODisplayConnect>"
      i=$((i + 1))
    done
    ;;
  "-r -k AppleClamshellState -d 1 -w0")
    if [ -f "$TEST_WORK/lid_closed" ]; then
      echo '"AppleClamshellState" = Yes'
    else
      echo '"AppleClamshellState" = No'
    fi
    ;;
  *)
    echo "unexpected ioreg $*" >&2
    exit 1
    ;;
esac
SH

cat > "$SHIM/ps" <<'SH'
#!/bin/bash
if [ "${1:-}" = "-p" ]; then
  pid=${2:-}
  recorded=$(cat "$TEST_WORK/auth.pid" 2>/dev/null || true)
  if [ -n "$pid" ] && [ "$pid" = "$recorded" ]; then
    mode=
    for arg in "$@"; do
      case "$arg" in
        command=) mode=cmd ;;
        uid=) mode=uid ;;
      esac
    done
    case "$mode" in
      cmd) echo "$TEST_WORK/fake-bin/xreal-wake-auth --host 127.0.0.1 --port 5900" ;;
      uid) id -u ;;
      *) exit 1 ;;
    esac
    exit 0
  fi
  echo "ps: no such process" >&2
  exit 1
fi
if [ "${1:-}" = "ax" ]; then
  if [ -f "$TEST_WORK/screensharingd_present" ]; then
    echo "/System/Library/CoreServices/RemoteManagement/screensharingd.bundle/Contents/MacOS/screensharingd"
  fi
  exit 0
fi
echo "unexpected ps $*" >&2
exit 1
SH

cat > "$SHIM/stat" <<'SH'
#!/bin/bash
if [ "${1:-}" = "-f" ] && [ "${2:-}" = "%u" ] && [ "${3:-}" = "/dev/console" ]; then
  if [ -f "$TEST_WORK/console_uid" ]; then
    cat "$TEST_WORK/console_uid"
  else
    echo 501
  fi
  exit 0
fi
exec /usr/bin/stat "$@"
SH

cat > "$SHIM/scutil" <<'SH'
#!/bin/bash
cat >/dev/null
val=$(cat "$TEST_WORK/console_store_uid" 2>/dev/null || echo 501)
printf '<dictionary> {\n  UID : %s\n}\n' "$val"
SH

cat > "$SHIM/dscl" <<'SH'
#!/bin/bash
if [ "${1:-}" = "." ] && [ "${2:-}" = "-list" ] && [ "${3:-}" = "/Users" ] && [ "${4:-}" = "UniqueID" ]; then
  if [ -f "$TEST_WORK/dscl_fail" ]; then
    echo "dscl failed" >&2
    exit 1
  fi
  if [ -f "$TEST_WORK/dscl_users" ]; then
    cat "$TEST_WORK/dscl_users"
  else
    printf 'gentooway 501\nxrealwake 598\n'
  fi
  exit 0
fi
echo "unexpected dscl $*" >&2
exit 1
SH

cat > "$SHIM/date" <<'SH'
#!/bin/bash
if [ "${1:-}" = "+%s" ] && [ -f "$TEST_WORK/fake_epoch" ]; then
  cat "$TEST_WORK/fake_epoch"
  exit 0
fi
exec /bin/date "$@"
SH

cat > "$SHIM/launchctl" <<'SH'
#!/bin/bash
if [ "${1:-}" = "print" ] && [ "${2:-}" = "system/com.apple.screensharing" ]; then
  if [ -f "$TEST_WORK/screensharing_unavailable" ]; then
    echo "Could not find service" >&2
    exit 113
  fi
  cat <<'EOF'
system/com.apple.screensharing = {
	program = /System/Library/CoreServices/RemoteManagement/screensharingd.bundle/Contents/MacOS/screensharingd
	event triggers = {
		Listener => {
			service name = vnc-server
		}
	}
}
EOF
  exit 0
fi
if [ "${1:-}" = "print" ] && [ "${2:-}" = "gui/${XREAL_WAKE_SS_UID:-598}" ]; then
  if [ -f "$TEST_WORK/gui_print_unknown" ]; then
    echo "Could not print domain: 1: Operation not permitted" >&2
    exit 1
  fi
  if [ -f "$TEST_WORK/xrealwake_gui_session" ]; then
    echo "gui/${XREAL_WAKE_SS_UID:-598} = {"
    echo '	type = login'
    echo '}'
    exit 0
  fi
  if [ -f "$TEST_WORK/gui_print_112" ]; then
    echo "Bad request."
    echo "Could not find domain for user gui: ${XREAL_WAKE_SS_UID:-598}" >&2
    exit 112
  fi
  echo "Could not print domain: 125: Domain does not support specified action" >&2
  exit 125
fi
if [ "${1:-}" = "bootout" ] && [ "${2:-}" = "gui/${XREAL_WAKE_SS_UID:-598}" ]; then
  echo "bootout $2" >> "$TEST_WORK/launchctl.log"
  count=$(cat "$TEST_WORK/bootout_count" 2>/dev/null || echo 0)
  count=$((count + 1))
  echo "$count" > "$TEST_WORK/bootout_count"
  if [ -f "$TEST_WORK/bootout_delay" ]; then
    sleep "$(cat "$TEST_WORK/bootout_delay" 2>/dev/null || echo 0)"
  fi
  if [ -f "$TEST_WORK/bootout_fail" ]; then
    if [ -f "$TEST_WORK/replug_on_bootout_fail" ]; then
      touch "$TEST_WORK/xreal_present"
    fi
    echo "Boot-out failed: 1: Operation not permitted" >&2
    exit 1
  fi
  if [ -f "$TEST_WORK/bootout_fail_once" ]; then
    rm -f "$TEST_WORK/bootout_fail_once"
    echo "Boot-out failed: 1: Operation not permitted" >&2
    exit 1
  fi
  if [ -f "$TEST_WORK/bootout_fail_second" ] && [ "$count" -eq 2 ]; then
    echo "Boot-out failed: 1: Operation not permitted" >&2
    exit 1
  fi
  if [ ! -f "$TEST_WORK/bootout_noop" ]; then
    rm -f "$TEST_WORK/xrealwake_gui_session"
    # Model macOS clearing console ownership on logout unless a test marks the
    # macOS 27 stale-console bug.
    if [ ! -f "$TEST_WORK/console_left_stale" ]; then
      echo 501 > "$TEST_WORK/console_uid"
      echo 501 > "$TEST_WORK/console_store_uid"
    fi
    if [ -f "$TEST_WORK/replug_during_bootout" ]; then
      touch "$TEST_WORK/xreal_present"
    fi
  fi
  exit 0
fi
echo "unexpected launchctl $*" >&2
exit 1
SH
chmod +x "$SHIM"/*

cat > "$WORK/fake-pm" <<'SH'
#!/bin/bash
echo "${1:-}" >> "$TEST_WORK/pm.log"
if [ "${1:-}" = "wake" ] && [ -f "$TEST_WORK/pm_fail_wake" ]; then exit 1; fi
if [ "${1:-}" = "release" ] && [ -f "$TEST_WORK/pm_fail_release" ]; then exit 1; fi
exit 0
SH
cat > "$WORK/fake-hid" <<'SH'
#!/bin/bash
echo "f19" >> "$TEST_WORK/hid.log"
if [ -f "$TEST_WORK/hid_fail" ]; then exit 1; fi
exit 0
SH
cat > "$FAKE_BIN/xreal-wake-auth" <<'SH'
#!/bin/bash
ready_file=
prev=
for arg in "$@"; do
  if [ "$prev" = "--ready-file" ]; then ready_file=$arg; fi
  prev=$arg
done
printf '%s\n' "$*" > "$TEST_WORK/auth.args"
pw=
IFS= read -r pw || true
if [ "$pw" != "test-password" ] || [ -f "$TEST_WORK/auth_reject" ]; then
  echo "bad-password" > "$TEST_WORK/auth.status"
  exit 3
fi
cleanup_auth() {
  [ -n "$ready_file" ] && rm -f "$ready_file"
  rm -f "$TEST_WORK/auth.pid"
  echo "stopped" > "$TEST_WORK/auth.status"
  exit 0
}
trap cleanup_auth TERM
trap 'exit 0' INT
printf '%s\n' "$$" > "$TEST_WORK/auth.pid"
printf '%s\n' "$$" > "$TEST_WORK/auth.last_pid"
: > "$TEST_WORK/xrealwake_gui_session"
printf '598\n' > "$TEST_WORK/console_uid"
printf '598\n' > "$TEST_WORK/console_store_uid"
if [ -f "$TEST_WORK/auth_delay" ]; then
  delay=$(cat "$TEST_WORK/auth_delay" 2>/dev/null || echo 0)
  sleep "$delay" &
  wait $! || true
fi
if [ -n "$ready_file" ]; then printf 'ready\n' > "$ready_file"; fi
echo "started" > "$TEST_WORK/auth.status"
if [ -f "$TEST_WORK/auth_exit_after" ]; then
  delay=$(cat "$TEST_WORK/auth_exit_after" 2>/dev/null || echo 0)
  rm -f "$TEST_WORK/auth_exit_after"
  sleep "$delay"
  [ -n "$ready_file" ] && rm -f "$ready_file"
  rm -f "$TEST_WORK/auth.pid"
  echo "exited" > "$TEST_WORK/auth.status"
  exit 0
fi
if [ -f "$TEST_WORK/auth_exit_always" ]; then
  delay=$(cat "$TEST_WORK/auth_exit_always" 2>/dev/null || echo 0)
  sleep "$delay"
  [ -n "$ready_file" ] && rm -f "$ready_file"
  rm -f "$TEST_WORK/auth.pid"
  echo "exited" > "$TEST_WORK/auth.status"
  exit 0
fi
while :; do sleep 0.05; done
SH
chmod +x "$WORK/fake-pm" "$WORK/fake-hid" "$FAKE_BIN/xreal-wake-auth"

export XREAL_WAKE_LOG="$STATE_DIR/xreal.log"
export XREAL_WAKE_STATE="$STATE_DIR/xreal.state"
export XREAL_WAKE_PID_FILE="$STATE_DIR/auth.pid"
export XREAL_WAKE_READY_FILE="$STATE_DIR/auth.ready"
export XREAL_WAKE_PM_HELPER="$WORK/fake-pm"
export XREAL_WAKE_HID_TICKLE="$WORK/fake-hid"
export XREAL_WAKE_AUTH_HELPER="$FAKE_BIN/xreal-wake-auth"
export XREAL_WAKE_PASSWORD_FILE="$WORK/secret/password"
export XREAL_WAKE_SS_USER=xrealwake
export XREAL_WAKE_SS_UID=598
export XREAL_WAKE_POLL=0.02
export XREAL_WAKE_DEBOUNCE_TICKS=1
export XREAL_WAKE_RELEASE_WAIT_TICKS=4
export XREAL_WAKE_READY_WAIT_TICKS=20
export XREAL_WAKE_READY_TICK_SECONDS=0.05
export XREAL_WAKE_SESSION_LOGOUT_WAIT_TICKS=4
export XREAL_WAKE_SESSION_CLEANUP_RETRY_SECONDS=0
export XREAL_WAKE_ATTACH_RETRY_SECONDS=0
export XREAL_WAKE_RESTORE_RETRY_SECONDS=0
export XREAL_WAKE_MAX_ATTACH_FAILURES=3
export XREAL_WAKE_MAX_POLLS=0

# shellcheck source=/dev/null
source "$ROOT/darwin/scripts/xreal-wake-probe.sh"
# The daemon resets PATH at startup; tests put the stubs first afterwards.
export PATH="$SHIM:/usr/bin:/bin:/usr/sbin:/sbin"

pass=0
fail=0
check() {
  local name=$1
  shift
  if "$@"; then
    printf 'PASS  %s\n' "$name"
    pass=$((pass + 1))
  else
    printf 'FAIL  %s\n' "$name"
    fail=$((fail + 1))
  fi
}
assert_eq() {
  local name=$1 expected=$2 actual=$3
  if [ "$expected" = "$actual" ]; then
    printf 'PASS  %s\n' "$name"
    pass=$((pass + 1))
  else
    printf 'FAIL  %s (expected %s, got %s)\n' "$name" "$expected" "$actual"
    fail=$((fail + 1))
  fi
}
file_has() { [ -f "$1" ] && grep -q -- "$2" "$1"; }
file_lacks() { [ ! -f "$1" ] || ! grep -q -- "$2" "$1"; }
count_lines() { grep -c -- "$1" "$2" 2>/dev/null || true; }

reset_case() {
  stop_auth_hold >/dev/null 2>&1 || true
  rm -rf "$STATE_DIR"
  mkdir -p "$STATE_DIR" "$WORK/secret"
  printf 'test-password\n' > "$WORK/secret/password"
  chmod 600 "$WORK/secret/password"
  rm -f "$WORK"/pmset.log "$WORK"/pmset_value "$WORK"/pm.log "$WORK"/hid.log \
    "$WORK"/auth.args "$WORK"/auth.pid "$WORK"/auth.status \
    "$WORK"/xreal_present "$WORK"/lid_closed "$WORK"/ext_count "$WORK"/ext_fail "$WORK"/usb_fail \
    "$WORK"/screensharingd_present "$WORK"/hid_fail "$WORK"/pm_fail_wake \
    "$WORK"/pm_fail_release "$WORK"/pmset_fail_read "$WORK"/pmset_fail_set \
    "$WORK"/pmset_fail_restore "$WORK"/pmset_fail_restore_once "$WORK"/pmset_omit \
    "$WORK"/auth_reject "$WORK"/auth_delay "$WORK"/auth_exit_after "$WORK"/auth_exit_always \
    "$WORK"/screensharing_unavailable "$WORK"/fake_epoch "$WORK"/main.out "$WORK"/main.err \
    "$WORK"/xrealwake_gui_session "$WORK"/console_uid "$WORK"/bootout_fail \
    "$WORK"/bootout_noop "$WORK"/console_stuck "$WORK"/launchctl.log \
    "$WORK"/gui_print_unknown "$WORK"/bootout_fail_once "$WORK"/replug_during_bootout \
    "$WORK"/dscl_fail "$WORK"/dscl_users "$WORK"/auth.last_pid \
    "$WORK"/bootout_delay "$WORK"/bootout_fail_second "$WORK"/bootout_count \
    "$WORK"/console_store_uid "$WORK"/console_left_stale \
    "$WORK"/replug_on_bootout_fail "$WORK"/gui_print_112
  LOG="$STATE_DIR/xreal.log"
  STATE_FILE="$STATE_DIR/xreal.state"
  PID_FILE="$STATE_DIR/auth.pid"
  READY_FILE="$STATE_DIR/auth.ready"
  AUTH_PID=""
  POLL_SECONDS=0.02
  DEBOUNCE_TICKS=1
  RELEASE_WAIT_TICKS=4
  READY_WAIT_TICKS=20
  READY_TICK_SECONDS=0.05
  SESSION_LOGOUT_WAIT_TICKS=4
  SESSION_CLEANUP_RETRY_SECONDS=0
  PREFLIGHT_RETRY_SECONDS=0
  PREFLIGHT_RECOVERY_GRACE_SECONDS=30
  ATTACH_RETRY_SECONDS=0
  RESTORE_RETRY_SECONDS=0
  MAX_ATTACH_FAILURES=3
  STABLE_HOLD_SECONDS=60
  MAX_POLLS=0
  power_restore_done=0
  power_release_done=0
  sleep_restore_done=0
  session_cleanup_complete=0
  hold_orig=
}

present_xreal() { touch "$WORK/xreal_present"; }
absent_xreal() { rm -f "$WORK/xreal_present"; }
set_lid_closed() { touch "$WORK/lid_closed"; }
set_lid_open() { rm -f "$WORK/lid_closed"; }
set_ext() { echo "$1" > "$WORK/ext_count"; }
wait_for_file() {
  local f=$1 i=0
  while [ ! -e "$f" ] && [ "$i" -lt 200 ]; do
    sleep 0.02
    i=$((i + 1))
  done
  [ -e "$f" ]
}
wait_for_log() {
  local pattern=$1 i=0
  while [ "$i" -lt 300 ]; do
    if [ -f "$LOG" ] && grep -q -- "$pattern" "$LOG" 2>/dev/null; then
      return 0
    fi
    sleep 0.02
    i=$((i + 1))
  done
  return 1
}
start_main_bg() {
  ( main ) >"$WORK/main.out" 2>"$WORK/main.err" &
  MAIN_PID=$!
}
wait_pid_gone() {
  local pid=$1 i=0
  while [ "$i" -lt 20 ]; do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  ! kill -0 "$pid" 2>/dev/null
}

# Advance one real watcher poll at a time. Leave the client readiness and
# teardown waits alone; only the interval between polls drives these events.
replay() (
  local scenario=$1 tick=0
  MAX_POLLS=$2
  POLL_SECONDS=fixture
  DEBOUNCE_TICKS=4
  echo 1000 > "$WORK/fake_epoch"
  present_xreal
  set_lid_closed
  sleep() {
    if [ "$1" != fixture ]; then
      command sleep "$@"
      return
    fi
    tick=$((tick + 1))
    case "$scenario:$tick" in
      lost:1|exit:1) rm -f "$STATE_FILE" ;;
      lost:5) cat "$STATE_FILE" > "$WORK/recovered"; absent_xreal ;;
      flap:1|flap:3|flap:5|flap:7|flap:9)
        rm -f "$READY_FILE"
        absent_xreal ;;
      flap:2|flap:4|flap:6|flap:8|flap:10) present_xreal ;;
      flap:11) absent_xreal ;;
      flap:15) present_xreal ;;
      rollback*:1) rm -f "$READY_FILE"; touch "$WORK/auth_reject" ;;
      rollback*:2)
        absent_xreal
        case "$scenario" in
          rollback-lid) set_lid_open ;;
          rollback-monitor) set_ext 1 ;;
          rollback-user) echo 1 > "$WORK/pmset_value" ;;
          rollback-unknown) touch "$WORK/usb_fail" ;;
        esac ;;
      rollback-gui:6) rm -f "$WORK/bootout_fail" ;;
    esac
    if file_has "$WORK/pmset.log" '^sleepnow$'; then
      echo "$tick" >> "$WORK/slept-by"
    fi
  }
  rm -f "$WORK/slept-by"
  main
)

for original in 0 1; do
  reset_case
  echo "$original" > "$WORK/pmset_value"
  replay lost 11
  assert_eq "lost state re-persists original $original while attached" "$original" "$(cat "$WORK/recovered")"
  assert_eq "lost state restores original $original after recovery" "$original" "$(cat "$WORK/pmset_value")"
  assert_eq "lost state releases once ($original)" 1 "$(count_lines '^release$' "$WORK/pm.log")"
  assert_eq "lost state sleeps only for original 0 ($original)" "$((1 - original))" "$(count_lines '^sleepnow$' "$WORK/pmset.log")"
  check "lost state leaves no GUI session ($original)" test ! -e "$WORK/xrealwake_gui_session"
done

reset_case
replay exit 2
assert_eq "exit with lost state restores original" 0 "$(cat "$WORK/pmset_value")"
assert_eq "exit with lost state releases once" 1 "$(count_lines '^release$' "$WORK/pm.log")"

reset_case
replay flap 11
assert_eq "single missing polls cannot replenish three-hold budget" 3 "$(count_lines '^wake$' "$WORK/pm.log")"
assert_eq "suppression releases once" 1 "$(count_lines '^release$' "$WORK/pm.log")"
check "brief absences never force sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'
reset_case
replay flap 16
assert_eq "confirmed unplug restores retry budget" 4 "$(count_lines '^wake$' "$WORK/pm.log")"

for scenario in rollback rollback-gui rollback-lid rollback-monitor rollback-user rollback-unknown; do
  reset_case
  if [ "$scenario" = rollback-gui ]; then touch "$WORK/bootout_fail"; fi
  replay "$scenario" 9
  assert_eq "$scenario attempts hold and recovery" 2 "$(count_lines '^wake$' "$WORK/pm.log")"
  assert_eq "$scenario releases once" 1 "$(count_lines '^release$' "$WORK/pm.log")"
  assert_eq "$scenario restores once" 1 "$(count_lines '^disablesleep 0$' "$WORK/pmset.log")"
  case "$scenario" in
    rollback|rollback-gui)
      assert_eq "$scenario sleeps once after unplug" 1 "$(count_lines '^sleepnow$' "$WORK/pmset.log")"
      check "$scenario waits for four absent polls" file_lacks "$WORK/slept-by" '^[1-5]$'
      if [ "$scenario" = rollback-gui ]; then
        check "rollback waits for GUI cleanup" file_lacks "$WORK/slept-by" '^6$'
      fi ;;
    *) check "$scenario inhibits sleep" file_lacks "$WORK/pmset.log" '^sleepnow$' ;;
  esac
done

# --- read/write state validation and fresh SleepDisabled --------------------
reset_case
check "write_state accepts 0" write_state 0
assert_eq "state file reads back 0" 0 "$(read_state)"
check "write_state accepts 1" write_state 1
assert_eq "state file reads back 1" 1 "$(read_state)"
if write_state 2; then check "write_state rejects invalid value" false; else check "write_state rejects invalid value" true; fi
printf 'bogus\n' > "$STATE_FILE"
if read_state >/dev/null; then check "read_state rejects invalid content" false; else check "read_state rejects invalid content" true; fi
rm -f "$STATE_FILE"
ln -s "$WORK/secret/password" "$STATE_FILE"
if read_state >/dev/null; then check "read_state rejects symlink" false; else check "read_state rejects symlink" true; fi
rm -f "$STATE_FILE"
touch "$WORK/pmset_omit"
assert_eq "fresh pmset without SleepDisabled reads as 0" 0 "$(sleep_disabled)"
check "fresh SleepDisabled read succeeds" sleep_disabled

# --- full attach + lid-closed detach -> sleep -------------------------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
if attach; then attach_rc=0; else attach_rc=$?; fi
assert_eq "attach succeeds" 0 "$attach_rc"
assert_eq "attach sets SleepDisabled=1" 1 "$(cat "$WORK/pmset_value")"
assert_eq "attach saves original state 0" 0 "$(read_state)"
check "attach calls xreal-pm wake" file_has "$WORK/pm.log" '^wake$'
check "attach calls HID F19 tickle" file_has "$WORK/hid.log" '^f19$'
check "attach starts auth helper" file_has "$WORK/auth.args" '--hold 0'
check "attach passes login user" file_has "$WORK/auth.args" '--user xrealwake'
check "attach passes ready-file" file_has "$WORK/auth.args" '--ready-file'
check "auth helper receives sops password" file_has "$WORK/auth.status" '^started$'
check "auth ready marker exists" file_has "$READY_FILE" '^ready$'
auth_pid=$(tr -dc '0-9' < "$PID_FILE" 2>/dev/null)
check "auth helper pid recorded" test "$auth_pid" = "$(cat "$WORK/auth.pid" 2>/dev/null)"
absent_xreal
set_lid_closed
set_ext 0
if detach; then detach_rc=0; else detach_rc=$?; fi
assert_eq "detach succeeds" 0 "$detach_rc"
assert_eq "detach restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "detach removes state file" test ! -e "$STATE_FILE"
check "detach removes pid/ready files" test ! -e "$PID_FILE" -a ! -e "$READY_FILE"
check "detach stops auth helper" wait_pid_gone "$auth_pid"
check "detach calls xreal-pm release" file_has "$WORK/pm.log" '^release$'
check "detach requests sleep when lid closed" file_has "$WORK/pmset.log" '^sleepnow$'

# --- lid open on detach leaves system awake --------------------------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_open
set_ext 0
attach
absent_xreal
set_lid_open
set_ext 0
if detach; then detach_rc=0; else detach_rc=$?; fi
assert_eq "detach with open lid succeeds" 0 "$detach_rc"
assert_eq "open lid restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "open lid does not request sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'

# --- external display present on detach leaves system awake ----------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
absent_xreal
set_lid_closed
set_ext 1
if detach; then detach_rc=0; else detach_rc=$?; fi
assert_eq "detach with external display succeeds" 0 "$detach_rc"
check "external display does not request sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'

# --- original SleepDisabled=1 is preserved and never forced to sleep --------
reset_case
echo 1 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
assert_eq "attach preserves saved original 1" 1 "$(read_state)"
absent_xreal
set_lid_closed
set_ext 0
if detach; then detach_rc=0; else detach_rc=$?; fi
assert_eq "detach with original no-sleep succeeds" 0 "$detach_rc"
assert_eq "no-sleep setting stays 1" 1 "$(cat "$WORK/pmset_value")"
check "original no-sleep does not force sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'

# --- failure after setting the flag reverts cleanly -------------------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
touch "$WORK/hid_fail"
if attach; then attach_rc=0; else attach_rc=$?; fi
if [ "$attach_rc" -ne 0 ]; then
  check "failed HID tickle fails attach" true
else
  check "failed HID tickle fails attach" false
fi
assert_eq "failed attach restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "failed attach removes state file" test ! -e "$STATE_FILE"
check "failed attach releases xreal-pm" file_has "$WORK/pm.log" '^release$'

# --- authentication rejection rolls back before becoming ready --------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
touch "$WORK/auth_reject"
if attach; then attach_rc=0; else attach_rc=$?; fi
if [ "$attach_rc" -ne 0 ]; then
  check "rejected auth fails attach" true
else
  check "rejected auth fails attach" false
fi
check "rejected auth never writes ready marker" test ! -e "$READY_FILE"
assert_eq "rejected auth restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "rejected auth removes state file" test ! -e "$STATE_FILE"
check "rejected auth releases xreal-pm" file_has "$WORK/pm.log" '^release$'

# --- preflight failures do not change power state or call helpers -----------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
rm -f "$WORK/secret/password"
if attach; then attach_rc=0; else attach_rc=$?; fi
if [ "$attach_rc" -ne 0 ]; then
  check "missing password fails attach" true
else
  check "missing password fails attach" false
fi
assert_eq "missing password leaves SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "missing password leaves no state" test ! -e "$STATE_FILE"
check "missing password skips wake helper" file_lacks "$WORK/pm.log" '^wake$'
check "missing password logs preflight error" file_has "$LOG" 'preflight: Screen Sharing password'

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
touch "$WORK/screensharing_unavailable"
if attach; then attach_rc=0; else attach_rc=$?; fi
if [ "$attach_rc" -ne 0 ]; then
  check "unavailable Screen Sharing fails attach" true
else
  check "unavailable Screen Sharing fails attach" false
fi
assert_eq "unavailable Screen Sharing leaves SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "unavailable Screen Sharing skips wake helper" file_lacks "$WORK/pm.log" '^wake$'
check "unavailable Screen Sharing logs preflight error" file_has "$LOG" 'Apple Screen Sharing service is not loaded'

# --- invalid saved state is never overwritten -------------------------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
printf 'bogus\n' > "$STATE_FILE"
if attach; then attach_rc=0; else attach_rc=$?; fi
if [ "$attach_rc" -ne 0 ]; then
  check "invalid saved state refuses attach" true
else
  check "invalid saved state refuses attach" false
fi
assert_eq "invalid saved state content preserved" bogus "$(cat "$STATE_FILE")"
assert_eq "invalid saved state leaves SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "invalid saved state skips wake helper" file_lacks "$WORK/pm.log" '^wake$'

# --- reused-state pmset failure requires full rollback ----------------------
reset_case
echo 1 > "$WORK/pmset_value"
present_xreal
set_lid_closed
printf '0\n' > "$STATE_FILE"
touch "$WORK/pmset_fail_set"
if attach; then attach_rc=0; else attach_rc=$?; fi
if [ "$attach_rc" -ne 0 ]; then
  check "reused-state pmset failure fails attach" true
else
  check "reused-state pmset failure fails attach" false
fi
check "reused-state failure releases RootDomain" file_has "$WORK/pm.log" '^release$'
assert_eq "reused-state failure restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "reused-state failure clears state after release" test ! -e "$STATE_FILE"

# --- restore failure keeps state and succeeds on retry ----------------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
absent_xreal
set_lid_closed
touch "$WORK/pm_fail_release"
if detach; then detach_rc=0; else detach_rc=$?; fi
if [ "$detach_rc" -ne 0 ]; then
  check "failed RootDomain release keeps restore pending" true
else
  check "failed RootDomain release keeps restore pending" false
fi
check "failed release keeps state file" test -e "$STATE_FILE"
assert_eq "failed release still restores SleepDisabled" 0 "$(cat "$WORK/pmset_value")"
rm -f "$WORK/pm_fail_release"
if detach; then detach_rc=0; else detach_rc=$?; fi
assert_eq "release retry completes detach" 0 "$detach_rc"
check "release retry clears state" test ! -e "$STATE_FILE"

# --- screensharingd release wait -------------------------------------------
reset_case
touch "$WORK/screensharingd_present"
RELEASE_WAIT_TICKS=1
if wait_screensharing_release; then
  check "screensharingd still present returns nonzero" false
else
  check "screensharingd still present returns nonzero" true
fi
check "release timeout warns in log" file_has "$LOG" 'screensharingd still present'
rm -f "$WORK/screensharingd_present"
if wait_screensharing_release; then
  check "screensharingd absent returns success" true
else
  check "screensharingd absent returns success" false
fi
reset_case
touch "$WORK/screensharingd_present"
present_xreal
set_lid_closed
RELEASE_WAIT_TICKS=2
wait_screensharing_release
assert_eq "release wait returns 2 when XREAL/lid returns" 2 "$?"

# --- hidden Screen Sharing GUI session cleanup ------------------------------
reset_case
if logout_xrealwake_session; then
  check "absent xrealwake GUI session is already clean" true
else
  check "absent xrealwake GUI session is already clean" false
fi
check "absent xrealwake GUI session does not bootout" file_lacks "$WORK/launchctl.log" '^bootout '

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
echo 598 > "$WORK/console_store_uid"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
assert_eq "logout_xrealwake_session logs out lingering session" 0 "$logout_rc"
check "session cleanup boots out only the xrealwake GUI domain" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "session cleanup removes lingering GUI session" test ! -e "$WORK/xrealwake_gui_session"
check "session cleanup logs completion" file_has "$LOG" 'SESSION: logged out xrealwake GUI session'
check "session cleanup verifies console ownership release" file_has "$LOG" 'console ownership released'
assert_eq "session cleanup leaves /dev/console owner clear" 501 "$(cat "$WORK/console_uid")"
assert_eq "session cleanup leaves dynamic store console uid clear" 501 "$(cat "$WORK/console_store_uid")"
check "session cleanup does not log stale-console recovery" file_lacks "$LOG" 'console ownership is still stale'

reset_case
echo 598 > "$WORK/console_uid"
echo 598 > "$WORK/console_store_uid"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "absent GUI session with stale console ownership fails cleanup" true
else
  check "absent GUI session with stale console ownership fails cleanup" false
fi
check "absent stale-console cleanup does not bootout a missing GUI domain" file_lacks "$WORK/launchctl.log" '^bootout '
check "absent stale-console cleanup logs reboot requirement" file_has "$LOG" 'GUI session is absent but console ownership is still stale'
check "absent stale-console cleanup reports stale UIDs" file_has "$LOG" '/dev/console uid=598, State:/Users/ConsoleUser uid=598'
check "absent stale-console cleanup says reboot required" file_has "$LOG" 'reboot is required to clear it'
assert_eq "absent stale-console cleanup leaves /dev/console unchanged" 598 "$(cat "$WORK/console_uid")"
assert_eq "absent stale-console cleanup leaves dynamic store unchanged" 598 "$(cat "$WORK/console_store_uid")"

reset_case
echo unknown > "$WORK/console_uid"
echo 598 > "$WORK/console_store_uid"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "unreadable /dev/console does not hide stale store ownership" true
else
  check "unreadable /dev/console does not hide stale store ownership" false
fi
check "partial stale diagnostic captures both sources" file_has "$LOG" '/dev/console uid=unknown, State:/Users/ConsoleUser uid=598'
check "partial stale diagnostic requires reboot" file_has "$LOG" 'reboot is required to clear it'

reset_case
touch "$WORK/xrealwake_gui_session"
echo 501 > "$WORK/console_uid"
echo 598 > "$WORK/console_store_uid"
touch "$WORK/console_left_stale"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "stale dynamic-store console uid after bootout fails cleanup" true
else
  check "stale dynamic-store console uid after bootout fails cleanup" false
fi
check "stale dynamic-store cleanup still boots out GUI domain" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "stale dynamic-store cleanup removes GUI session" test ! -e "$WORK/xrealwake_gui_session"
check "stale dynamic-store cleanup reports reboot requirement" file_has "$LOG" 'console ownership is still stale'
check "stale dynamic-store cleanup reports store UID" file_has "$LOG" '/dev/console uid=501, State:/Users/ConsoleUser uid=598'
check "stale dynamic-store cleanup does not report release" file_lacks "$LOG" 'console ownership released'
assert_eq "stale dynamic-store cleanup leaves store UID unchanged" 598 "$(cat "$WORK/console_store_uid")"

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
echo 598 > "$WORK/console_store_uid"
touch "$WORK/console_left_stale"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "stale console ownership after bootout fails cleanup" true
else
  check "stale console ownership after bootout fails cleanup" false
fi
check "stale console cleanup removes GUI session" test ! -e "$WORK/xrealwake_gui_session"
check "stale console cleanup logs stale error" file_has "$LOG" 'GUI session is absent but console ownership is still stale'
check "stale console cleanup leaves /dev/console unchanged" test "$(cat "$WORK/console_uid")" = 598
check "stale console cleanup leaves dynamic store unchanged" test "$(cat "$WORK/console_store_uid")" = 598
check "stale console cleanup does not log success" file_lacks "$LOG" 'console ownership released'

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
touch "$WORK/bootout_fail"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "failed GUI session bootout fails cleanup" true
else
  check "failed GUI session bootout fails cleanup" false
fi
check "failed GUI session bootout is logged" file_has "$LOG" 'launchctl bootout gui/598 failed'

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
touch "$WORK/gui_print_unknown"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "unknown GUI domain state fails cleanup closed" true
else
  check "unknown GUI domain state fails cleanup closed" false
fi
check "unknown GUI domain state does not bootout" file_lacks "$WORK/launchctl.log" '^bootout '
check "unknown GUI domain state is logged" file_has "$LOG" 'cannot determine whether xrealwake GUI session exists'

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
attach
touch "$WORK/bootout_noop"
SESSION_LOGOUT_WAIT_TICKS=1
cleanup
assert_eq "exit cleanup restores power even when GUI logout stalls" 0 "$(cat "$WORK/pmset_value")"
check "exit cleanup clears state after power restore despite failed logout" test ! -e "$STATE_FILE"
check "exit cleanup logs incomplete restore" file_has "$LOG" 'EXIT restore incomplete'
restore_line=$(grep -n 'RESTORE: verified SleepDisabled=0 restored' "$LOG" 2>/dev/null | head -1 | cut -d: -f1)
logout_line=$(grep -n 'SESSION: logging out xrealwake GUI session' "$LOG" 2>/dev/null | head -1 | cut -d: -f1)
if [ -n "$restore_line" ] && [ -n "$logout_line" ] && [ "$restore_line" -lt "$logout_line" ]; then
  check "exit cleanup restores power before slow logout" true
else
  check "exit cleanup restores power before slow logout" false
fi
CLEANED=0

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
printf 'gentooway 501\nsomeoneelse 598\n' > "$WORK/dscl_users"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "mismatched UID owner refuses GUI bootout" true
else
  check "mismatched UID owner refuses GUI bootout" false
fi
check "mismatched UID owner does not bootout" file_lacks "$WORK/launchctl.log" '^bootout '
check "mismatched UID owner is logged" file_has "$LOG" 'UID 598 is not owned uniquely by xrealwake'

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
touch "$WORK/dscl_fail"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "dscl failure refuses GUI bootout" true
else
  check "dscl failure refuses GUI bootout" false
fi
check "dscl failure does not bootout" file_lacks "$WORK/launchctl.log" '^bootout '

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
touch "$WORK/bootout_noop"
SESSION_LOGOUT_WAIT_TICKS=2
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
if [ "$logout_rc" -ne 0 ]; then
  check "bootout success with lingering domain fails cleanup" true
else
  check "bootout success with lingering domain fails cleanup" false
fi
check "lingering domain remains after bootout noop" test -e "$WORK/xrealwake_gui_session"
check "lingering domain timeout is logged" file_has "$LOG" 'GUI domain did not clear'

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
check "attach fixture created Screen Sharing GUI session" test -e "$WORK/xrealwake_gui_session"
absent_xreal
if detach; then detach_rc=0; else detach_rc=$?; fi
assert_eq "detach succeeds while logging out GUI session" 0 "$detach_rc"
check "detach boots out xrealwake GUI domain" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "detach leaves no xrealwake GUI session" test ! -e "$WORK/xrealwake_gui_session"
check "detach logs GUI session cleanup" file_has "$LOG" 'SESSION: logged out xrealwake GUI session'

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
absent_xreal
touch "$WORK/bootout_fail"
if detach; then detach_rc=0; else detach_rc=$?; fi
if [ "$detach_rc" -ne 0 ]; then
  check "detach with failed GUI session cleanup stays pending" true
else
  check "detach with failed GUI session cleanup stays pending" false
fi
check "failed cleanup clears state once power is restored" test ! -e "$STATE_FILE"
assert_eq "failed cleanup still restores SleepDisabled" 0 "$(cat "$WORK/pmset_value")"
check "failed cleanup leaves unlogged GUI session" test -e "$WORK/xrealwake_gui_session"
rm -f "$WORK/bootout_fail"
if logout_xrealwake_session; then logout_rc=0; else logout_rc=$?; fi
assert_eq "cleanup-only retry clears failed GUI logout" 0 "$logout_rc"
check "cleanup-only retry removes xrealwake GUI session" test ! -e "$WORK/xrealwake_gui_session"

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
absent_xreal
touch "$WORK/replug_during_bootout"
if detach; then detach_rc=0; else detach_rc=$?; fi
assert_eq "detach replug during GUI logout reacquires hold" 2 "$detach_rc"
check "replug during GUI logout runs wake again" test "$(count_lines '^wake$' "$WORK/pm.log")" -eq 2
check "replug during GUI logout does not release RootDomain" file_lacks "$WORK/pm.log" '^release$'
check "replug during GUI logout keeps saved state" test -e "$STATE_FILE"
check "replug during GUI logout logs reacquire" file_has "$LOG" 'reacquiring hold after successful GUI cleanup'
check "replug during GUI logout does not sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
absent_xreal
touch "$WORK/bootout_fail" "$WORK/replug_on_bootout_fail"
if detach; then detach_rc=0; else detach_rc=$?; fi
if [ "$detach_rc" -ne 0 ]; then
  check "failed GUI cleanup with replug stays pending" true
else
  check "failed GUI cleanup with replug stays pending" false
fi
check "failed GUI cleanup with replug does not reacquire" file_has "$LOG" 'not reacquiring hold while GUI session cleanup is incomplete'
assert_eq "failed GUI cleanup with replug runs wake once" 1 "$(count_lines '^wake$' "$WORK/pm.log")"
assert_eq "failed GUI cleanup with replug logs one attach" 1 "$(count_lines 'ATTACH: Screen Sharing auth hold active' "$LOG")"
check "failed GUI cleanup with replug clears state after power restore" test ! -e "$STATE_FILE"
assert_eq "failed GUI cleanup with replug restores SleepDisabled" 0 "$(cat "$WORK/pmset_value")"
check "failed GUI cleanup with replug leaves unlogged GUI session" test -e "$WORK/xrealwake_gui_session"

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
touch "$WORK/console_left_stale"
absent_xreal
if detach; then detach_rc=0; else detach_rc=$?; fi
if [ "$detach_rc" -ne 0 ]; then
  check "detach with stale console ownership stays pending" true
else
  check "detach with stale console ownership stays pending" false
fi
check "detach stale console boots out GUI session" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "detach stale console removes GUI session" test ! -e "$WORK/xrealwake_gui_session"
check "detach stale console logs stale-console error" file_has "$LOG" 'GUI session is absent but console ownership is still stale'
check "detach stale console says reboot required" file_has "$LOG" 'reboot is required to clear it'
check "detach stale console clears saved state after power restoration" test ! -e "$STATE_FILE"
assert_eq "detach stale console still restores SleepDisabled" 0 "$(cat "$WORK/pmset_value")"
check "detach stale console logs cleanup pending" file_has "$LOG" 'GUI session cleanup failed; holding attachment until cleanup succeeds'
check "detach stale console does not report release" file_lacks "$LOG" 'console ownership released'
check "detach stale console does not sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
echo 0.5 > "$WORK/auth_delay"
READY_WAIT_TICKS=2
READY_TICK_SECONDS=0.05
if attach; then attach_rc=0; else attach_rc=$?; fi
if [ "$attach_rc" -ne 0 ]; then
  check "rollback after GUI login before readiness fails attach" true
else
  check "rollback after GUI login before readiness fails attach" false
fi
check "rollback logs out GUI session created before readiness" file_has "$LOG" 'SESSION: logged out xrealwake GUI session'
check "rollback bootouts GUI session created before readiness" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "rollback removes GUI session created before readiness" test ! -e "$WORK/xrealwake_gui_session"
assert_eq "rollback restores SleepDisabled after pre-ready login" 0 "$(cat "$WORK/pmset_value")"
check "rollback clears state after pre-ready login" test ! -e "$STATE_FILE"
last_auth_pid=$(cat "$WORK/auth.last_pid" 2>/dev/null || true)
if [ -n "$last_auth_pid" ] && ! kill -0 "$last_auth_pid" 2>/dev/null; then
  auth_gone=1
else
  auth_gone=0
fi
assert_eq "rollback stops pre-ready auth helper" 1 "$auth_gone"
check "rollback pre-ready auth helper recorded stop" file_has "$WORK/auth.status" '^stopped$'

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
attach
absent_xreal
touch "$WORK/replug_during_bootout" "$WORK/bootout_fail_second"
echo 0.5 > "$WORK/auth_delay"
READY_WAIT_TICKS=2
READY_TICK_SECONDS=0.05
if detach; then detach_rc=0; else detach_rc=$?; fi
if [ "$detach_rc" -ne 0 ]; then
  check "detach keeps pending restore when reattach rollback fails cleanup" true
else
  check "detach keeps pending restore when reattach rollback fails cleanup" false
fi
check "failed reattach rollback clears saved state after power restore" test ! -e "$STATE_FILE"
check "failed reattach rollback keeps unlogged GUI session" test -e "$WORK/xrealwake_gui_session"
check "failed reattach rollback attempts second bootout" test "$(count_lines '^bootout gui/598$' "$WORK/launchctl.log")" -eq 2
check "failed reattach rollback logs failure" file_has "$LOG" 'reattach during GUI session cleanup failed'

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_log 'SESSION: logged out xrealwake GUI session'; then
  check "main startup clears stale xrealwake GUI session while running" true
else
  check "main startup clears stale xrealwake GUI session while running" false
fi
check "main startup boots out stale GUI session" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "main startup still running after live cleanup" kill -0 "$MAIN_PID"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
touch "$WORK/bootout_fail"
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_log 'SESSION: cleanup failed; retrying'; then
  check "main startup logs failed cleanup retry" true
else
  check "main startup logs failed cleanup retry" false
fi
check "failed startup cleanup keeps GUI session" test -e "$WORK/xrealwake_gui_session"
check "watcher still running after failed startup cleanup" kill -0 "$MAIN_PID"
rm -f "$WORK/bootout_fail"
if wait_for_log 'SESSION: logged out xrealwake GUI session'; then
  check "main startup retries and clears failed GUI cleanup" true
else
  check "main startup retries and clears failed GUI cleanup" false
fi
check "retried startup cleanup removes GUI session" test ! -e "$WORK/xrealwake_gui_session"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
present_xreal
set_lid_closed
echo 0.3 > "$WORK/bootout_delay"
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_file "$WORK/launchctl.log"; then
  set_lid_open
fi
if wait_for_log 'SESSION: logged out xrealwake GUI session'; then
  check "startup cleanup finishes after lid opens during bootout" true
else
  check "startup cleanup finishes after lid opens during bootout" false
fi
sleep 0.15
check "startup cleanup rechecks wanted state before attaching" test ! -e "$WORK/auth.args"
check "startup cleanup does not attach after lid opened" file_lacks "$LOG" 'ATTACH: Screen Sharing auth hold active'
check "startup recheck watcher still running" kill -0 "$MAIN_PID"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
present_xreal
set_lid_closed
touch "$WORK/bootout_fail"
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_log 'SESSION: cleanup failed; retrying'; then
  check "startup cleanup failure is observed" true
else
  check "startup cleanup failure is observed" false
fi
sleep 0.1
check "startup cleanup failure blocks attachment" test ! -e "$WORK/auth.args"
check "startup cleanup failure logs no attachment" file_lacks "$LOG" 'ATTACH: Screen Sharing auth hold active'
rm -f "$WORK/bootout_fail"
if wait_for_log 'ATTACH: Screen Sharing auth hold active'; then
  check "startup promotes to attachment after cleanup succeeds" true
else
  check "startup promotes to attachment after cleanup succeeds" false
fi
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

reset_case
touch "$WORK/xrealwake_gui_session"
echo 598 > "$WORK/console_uid"
echo 598 > "$WORK/console_store_uid"
touch "$WORK/console_left_stale"
present_xreal
set_lid_closed
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_log 'GUI session is absent but console ownership is still stale'; then
  check "main startup reports stale protected console state" true
else
  check "main startup reports stale protected console state" false
fi
check "startup stale cleanup boots out GUI session" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "startup stale cleanup removes GUI session" test ! -e "$WORK/xrealwake_gui_session"
check "startup stale cleanup keeps retry pending" file_has "$LOG" 'SESSION: cleanup failed; retrying'
sleep 0.1
check "startup stale cleanup blocks attachment" test ! -e "$WORK/auth.args"
check "startup stale cleanup logs no attachment" file_lacks "$LOG" 'ATTACH: Screen Sharing auth hold active'
check "startup stale cleanup watcher still running" kill -0 "$MAIN_PID"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

reset_case
echo 1 > "$WORK/pmset_value"
printf '0\n' > "$STATE_FILE"
present_xreal
set_lid_closed
echo 598 > "$WORK/console_uid"
echo 598 > "$WORK/console_store_uid"
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_log 'GUI session is absent but console ownership is still stale'; then
  check "startup saved state reports stale console state" true
else
  check "startup saved state reports stale console state" false
fi
i=0
while [ -e "$STATE_FILE" ] && [ "$i" -lt 100 ]; do
  sleep 0.02
  i=$((i + 1))
done
check "startup stale saved state clears state after power restore" test ! -e "$STATE_FILE"
assert_eq "startup stale saved state restores SleepDisabled" 0 "$(cat "$WORK/pmset_value")"
assert_eq "startup stale saved state releases RootDomain" 1 "$(count_lines '^release$' "$WORK/pm.log")"
sleep 0.05
check "startup stale saved state blocks reattach" test ! -e "$READY_FILE"
check "startup stale saved state logs no attachment" file_lacks "$LOG" 'ATTACH: Screen Sharing auth hold active'
echo 1 > "$WORK/pmset_value"
: > "$WORK/pmset.log"
: > "$WORK/pm.log"
sleep 0.2
assert_eq "stale cleanup retry preserves later user SleepDisabled=1" 1 "$(cat "$WORK/pmset_value")"
check "stale cleanup retry does not repeat pmset" file_lacks "$WORK/pmset.log" 'disablesleep'
check "stale cleanup retry does not repeat RootDomain release" file_lacks "$WORK/pm.log" '^release$'
check "stale startup saved-state watcher still running" kill -0 "$MAIN_PID"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: stale detach cleanup blocks replug and preserves power -------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_file "$READY_FILE"; then
  check "stale detach replug initial attach ready" true
else
  check "stale detach replug initial attach ready" false
fi
touch "$WORK/console_left_stale"
absent_xreal
if wait_for_log 'GUI session is absent but console ownership is still stale'; then
  check "stale detach logs cleanup error" true
else
  check "stale detach logs cleanup error" false
fi
if wait_for_log 'RESTORE: GUI session cleanup still pending'; then
  check "stale detach enters pending cleanup without reattach" true
else
  check "stale detach enters pending cleanup without reattach" false
fi
check "stale detach clears state after power restore" test ! -e "$STATE_FILE"
assert_eq "stale detach restores SleepDisabled" 0 "$(cat "$WORK/pmset_value")"
: > "$WORK/pmset.log"
: > "$WORK/pm.log"
echo 1 > "$WORK/pmset_value"
present_xreal
sleep 0.25
check "stale detach replug does not reacquire hold" test ! -e "$READY_FILE"
assert_eq "stale detach replug runs no new wake" 0 "$(count_lines '^wake$' "$WORK/pm.log")"
assert_eq "stale detach replug logs one attachment" 1 "$(count_lines 'ATTACH: Screen Sharing auth hold active' "$LOG")"
assert_eq "stale detach replug preserves later user SleepDisabled=1" 1 "$(cat "$WORK/pmset_value")"
check "stale detach replug does not repeat pmset" file_lacks "$WORK/pmset.log" 'disablesleep'
check "stale detach replug does not repeat RootDomain release" file_lacks "$WORK/pm.log" '^release$'
check "stale detach replug watcher still running" kill -0 "$MAIN_PID"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: pre-logout reattach failure must still clean GUI session ----
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_file "$READY_FILE"; then
  check "pre-logout reattach failure initial attach ready" true
else
  check "pre-logout reattach failure initial attach ready" false
fi
touch "$WORK/screensharingd_present" "$WORK/screensharing_unavailable"
absent_xreal
if wait_for_log 'DETACH: XREAL/lid condition absent'; then
  check "pre-logout reattach failure enters teardown wait" true
else
  check "pre-logout reattach failure enters teardown wait" false
fi
present_xreal
if wait_for_log 'DETACH: XREAL/lid returned during teardown; reacquiring hold'; then
  check "pre-logout reattach failure tries reattach" true
else
  check "pre-logout reattach failure tries reattach" false
fi
if wait_for_log 'reattach during teardown failed'; then
  check "pre-logout reattach failure logs failed reattach" true
else
  check "pre-logout reattach failure logs failed reattach" false
fi
rm -f "$WORK/screensharingd_present"
absent_xreal
if wait_for_log 'RESTORE: pending hold restored and cleared'; then
  check "pre-logout reattach failure eventually restores" true
else
  check "pre-logout reattach failure eventually restores" false
fi
check "pre-logout reattach failure cleans up existing GUI session" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "pre-logout reattach failure leaves no GUI session" test ! -e "$WORK/xrealwake_gui_session"
assert_eq "pre-logout reattach failure logs one attachment" 1 "$(count_lines 'ATTACH: Screen Sharing auth hold active' "$LOG")"
check "pre-logout reattach failure clears state" test ! -e "$STATE_FILE"
assert_eq "pre-logout reattach failure restores SleepDisabled" 0 "$(cat "$WORK/pmset_value")"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: late cleanup retry still runs the sleep decision -------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_file "$READY_FILE"; then
  check "late cleanup sleep initial attach ready" true
else
  check "late cleanup sleep initial attach ready" false
fi
touch "$WORK/console_left_stale"
absent_xreal
if wait_for_log 'RESTORE: GUI session cleanup still pending'; then
  check "late cleanup sleep reaches pending cleanup" true
else
  check "late cleanup sleep reaches pending cleanup" false
fi
i=0
while [ -e "$STATE_FILE" ] && [ "$i" -lt 100 ]; do
  sleep 0.02
  i=$((i + 1))
done
check "late cleanup sleep state cleared after power restore" test ! -e "$STATE_FILE"
echo 501 > "$WORK/console_uid"
echo 501 > "$WORK/console_store_uid"
if wait_for_log 'RESTORE: pending hold restored and cleared'; then
  check "late cleanup sleep completes after cleanup clears" true
else
  check "late cleanup sleep completes after cleanup clears" false
fi
i=0
while ! grep -q '^sleepnow$' "$WORK/pmset.log" 2>/dev/null && [ "$i" -lt 200 ]; do
  sleep 0.02
  i=$((i + 1))
done
check "late cleanup sleep forces sleep when setting unchanged" file_has "$WORK/pmset.log" '^sleepnow$'
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_file "$READY_FILE"; then
  check "late cleanup changed setting initial attach ready" true
else
  check "late cleanup changed setting initial attach ready" false
fi
touch "$WORK/console_left_stale"
absent_xreal
if wait_for_log 'RESTORE: GUI session cleanup still pending'; then
  check "late cleanup changed setting reaches pending cleanup" true
else
  check "late cleanup changed setting reaches pending cleanup" false
fi
i=0
while [ -e "$STATE_FILE" ] && [ "$i" -lt 100 ]; do
  sleep 0.02
  i=$((i + 1))
done
: > "$WORK/pmset.log"
echo 1 > "$WORK/pmset_value"
echo 501 > "$WORK/console_uid"
echo 501 > "$WORK/console_store_uid"
if wait_for_log 'RESTORE: pending hold restored and cleared'; then
  check "late cleanup changed setting completes after cleanup clears" true
else
  check "late cleanup changed setting completes after cleanup clears" false
fi
if wait_for_log 'SleepDisabled changed to 1 (original 0)'; then
  check "late cleanup rechecks changed SleepDisabled" true
else
  check "late cleanup rechecks changed SleepDisabled" false
fi
assert_eq "late cleanup preserves later user SleepDisabled=1" 1 "$(cat "$WORK/pmset_value")"
check "late cleanup changed setting does not force sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: existing log permissions are tightened ----------------------
reset_case
printf 'old log\n' > "$LOG"
chmod 644 "$LOG"
POLL_SECONDS=0.01
MAX_POLLS=1
( main ) >"$WORK/main.out" 2>"$WORK/main.err"
assert_eq "main loop tightens existing log permissions" 600 "$(/usr/bin/stat -f %Lp "$LOG")"

# --- main loop: fresh machine, lid closed, omitted SleepDisabled ------------
reset_case
touch "$WORK/pmset_omit"
present_xreal
set_lid_closed
POLL_SECONDS=0.01
MAX_POLLS=2
( main ) >"$WORK/main.out" 2>"$WORK/main.err"
assert_eq "main loop succeeds on fresh SleepDisabled state" 0 "$?"
check "main loop attaches with fresh omitted SleepDisabled" file_has "$LOG" 'ATTACH: Screen Sharing auth hold active'
assert_eq "main loop cleanup restores fresh state to 0" 0 "$(cat "$WORK/pmset_value")"
check "main loop cleanup removes state" test ! -e "$STATE_FILE"

# --- main loop: lid-open gating and opening lid during a hold ---------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_open
POLL_SECONDS=0.02
MAX_POLLS=80
start_main_bg
sleep 0.15
check "lid open with XREAL does not attach" test ! -e "$WORK/auth.args"
set_lid_closed
if wait_for_file "$READY_FILE"; then
  check "closing lid with XREAL attached starts hold" true
else
  check "closing lid with XREAL attached starts hold" false
fi
set_lid_open
if wait_for_log 'DETACH: lid open; leaving system awake'; then
  check "opening lid during hold tears it down" true
else
  check "opening lid during hold tears it down" false
fi
wait "$MAIN_PID"
check "lid-open teardown does not force sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'
assert_eq "lid-open teardown restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "lid-open teardown clears state" test ! -e "$STATE_FILE"

# --- main loop: auth helper exits after ready -> bounded recovery -----------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
echo 0.3 > "$WORK/auth_exit_after"
POLL_SECONDS=0.02
MAX_POLLS=150
start_main_bg
if wait_for_log 'HOLD: recovered authenticated hold'; then
  check "main loop recovers a lost authenticated hold" true
else
  check "main loop recovers a lost authenticated hold" false
fi
wait "$MAIN_PID"
check "auth recovery logs missing hold" file_has "$LOG" 'auth hold missing; attempting recovery'
assert_eq "auth recovery runs wake twice" 2 "$(count_lines '^wake$' "$WORK/pm.log")"
assert_eq "auth recovery cleanup restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "auth recovery cleanup clears state" test ! -e "$STATE_FILE"

# --- main loop: repeated short-lived sessions are bounded -------------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
echo 0.15 > "$WORK/auth_exit_always"
POLL_SECONDS=0.02
MAX_POLLS=300
MAX_ATTACH_FAILURES=3
STABLE_HOLD_SECONDS=60
start_main_bg
if wait_for_log 'RESTORE: pending hold restored and cleared'; then
  check "repeated short-lived sessions restore at runtime" true
else
  check "repeated short-lived sessions restore at runtime" false
fi
check "watcher still running when runtime restoration observed" kill -0 "$MAIN_PID"
check "repeated short-lived sessions suppress" file_has "$LOG" 'HOLD: repeated hold loss (3)'
check "short-lived suppression logs restore intent" file_has "$LOG" 'restoring power state and suppressing until XREAL unplugs or lid opens'
assert_eq "short-lived sessions stop after three holds" 3 "$(count_lines '^wake$' "$WORK/pm.log")"
assert_eq "short-lived runtime restoration sets SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "short-lived runtime restoration clears state" test ! -e "$STATE_FILE"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: restore failure retries until verified ----------------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
touch "$WORK/pmset_fail_restore_once"
POLL_SECONDS=0.02
MAX_POLLS=80
start_main_bg
if wait_for_file "$READY_FILE"; then :; else check "restore-retry initial attach" false; fi
absent_xreal
if wait_for_log 'RESTORE: pending hold restored and cleared'; then
  check "main loop retries failed restoration" true
else
  check "main loop retries failed restoration" false
fi
wait "$MAIN_PID"
assert_eq "failed restoration kept state until retry" 1 "$(count_lines 'restore failed; retrying in' "$LOG")"
assert_eq "retry restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "retry clears saved state" test ! -e "$STATE_FILE"
check "retry does not repeat completed RootDomain release" test "$(count_lines '^release$' "$WORK/pm.log")" -eq 1
check "retry repeats only failed pmset restoration" test "$(count_lines '^disablesleep 0$' "$WORK/pmset.log")" -eq 2
check "pending restore runs sleep decision after unplug" file_has "$WORK/pmset.log" '^sleepnow$'

# --- main loop: pending restore reattaches instead of releasing ------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
touch "$WORK/pmset_fail_restore_once"
RESTORE_RETRY_SECONDS=2
POLL_SECONDS=0.02
MAX_POLLS=120
start_main_bg
if wait_for_file "$READY_FILE"; then :; else check "pending-restore initial attach" false; fi
absent_xreal
wait_for_log 'restore failed; retrying in 2s'
present_xreal
if wait_for_log 'RESTORE: reacquired hold instead of restoring'; then
  check "replug during pending restore reacquires hold" true
else
  check "replug during pending restore reacquires hold" false
fi
wait "$MAIN_PID"
check "replug during pending restore does not sleep" file_lacks "$WORK/pmset.log" '^sleepnow$'
assert_eq "pending-restore reattach runs wake twice" 2 "$(count_lines '^wake$' "$WORK/pm.log")"
assert_eq "pending-restore reattach restores SleepDisabled=0 on cleanup" 0 "$(cat "$WORK/pmset_value")"
check "pending-restore reattach clears state" test ! -e "$STATE_FILE"

# --- main loop: active XREAL waits for attach retry instead of restoring ----
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
touch "$WORK/pmset_fail_restore_once"
RESTORE_RETRY_SECONDS=1
ATTACH_RETRY_SECONDS=6
POLL_SECONDS=0.02
MAX_POLLS=500
echo 1000 > "$WORK/fake_epoch"
start_main_bg
active_wait_ok=1
if ! wait_for_file "$READY_FILE"; then active_wait_ok=0; fi
absent_xreal
if ! wait_for_log 'DETACH: restore failed; retrying in 1s'; then active_wait_ok=0; fi
touch "$WORK/pmset_fail_set" "$WORK/pmset_fail_restore"
present_xreal
if ! wait_for_log 'reattach failed with saved state; restoration still pending (retry 2s)'; then active_wait_ok=0; fi
check "active-wait reached retry state before clock advance" test "$active_wait_ok" = 1
if [ "$active_wait_ok" = 1 ]; then
  echo 1003 > "$WORK/fake_epoch"
  sleep 0.3
  assert_eq "active XREAL waits for attach retry instead of restoring" 0 "$(count_lines 'RESTORE: still pending after failure' "$LOG")"
fi
check "active-wait watcher still running" kill -0 "$MAIN_PID"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: recovery grace restores power when prerequisites vanish -----
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
echo 1000 > "$WORK/fake_epoch"
echo 0.3 > "$WORK/auth_exit_after"
POLL_SECONDS=0.02
MAX_POLLS=400
PREFLIGHT_RETRY_SECONDS=1
PREFLIGHT_RECOVERY_GRACE_SECONDS=5
start_main_bg
if wait_for_file "$READY_FILE"; then :; else check "grace initial hold ready" false; fi
touch "$WORK/screensharing_unavailable"
if wait_for_log 'HOLD: prerequisites unavailable; rechecking in 1s'; then
  check "prerequisite loss logs retry" true
else
  check "prerequisite loss logs retry" false
fi
echo 1004 > "$WORK/fake_epoch"
sleep 0.25
assert_eq "within recovery grace does not restore yet" 0 "$(count_lines 'HOLD: prerequisites unavailable beyond grace' "$LOG")"
echo 1006 > "$WORK/fake_epoch"
if wait_for_log 'RESTORE: recovery grace restored power state'; then
  check "recovery grace expiry restores power" true
else
  check "recovery grace expiry restores power" false
fi
check "recovery grace clears state" test ! -e "$STATE_FILE"
assert_eq "recovery grace restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
rm -f "$WORK/screensharing_unavailable"
echo 1012 > "$WORK/fake_epoch"
if wait_for_file "$READY_FILE"; then
  check "prerequisite recovery resumes attachment after grace" true
else
  check "prerequisite recovery resumes attachment after grace" false
fi
check "recovery grace does not suppress later attachment" file_lacks "$LOG" 'giving up until'
check "recovery grace watcher still running" kill -0 "$MAIN_PID"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: pending restore grace when prerequisites unavailable ---------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
echo 1000 > "$WORK/fake_epoch"
touch "$WORK/pmset_fail_restore_once"
POLL_SECONDS=0.02
MAX_POLLS=400
PREFLIGHT_RETRY_SECONDS=1
PREFLIGHT_RECOVERY_GRACE_SECONDS=5
RESTORE_RETRY_SECONDS=1
start_main_bg
if wait_for_file "$READY_FILE"; then :; else check "pending-grace initial attach" false; fi
absent_xreal
if wait_for_log 'DETACH: restore failed; retrying in 1s'; then
  check "pending-grace detach restore failure observed" true
else
  check "pending-grace detach restore failure observed" false
fi
touch "$WORK/screensharing_unavailable"
present_xreal
if wait_for_log 'RESTORE: prerequisites unavailable; rechecking in 1s'; then
  check "pending restore logs unavailable prerequisites" true
else
  check "pending restore logs unavailable prerequisites" false
fi
echo 1004 > "$WORK/fake_epoch"
sleep 0.25
assert_eq "pending restore within grace does not restore yet" 0 "$(count_lines 'RESTORE: prerequisites unavailable beyond grace' "$LOG")"
echo 1006 > "$WORK/fake_epoch"
if wait_for_log 'RESTORE: pending hold restored and cleared'; then
  check "pending restore grace expiry restores power" true
else
  check "pending restore grace expiry restores power" false
fi
check "pending restore grace clears state" test ! -e "$STATE_FILE"
assert_eq "pending restore grace restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "pending restore grace watcher still running" kill -0 "$MAIN_PID"
rm -f "$WORK/screensharing_unavailable"
echo 1012 > "$WORK/fake_epoch"
if wait_for_file "$READY_FILE"; then
  check "prerequisites later available attach after pending grace restore" true
else
  check "prerequisites later available attach after pending grace restore" false
fi
check "pending restore grace does not suppress later attachment" file_lacks "$LOG" 'giving up until'
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: replug during screensharingd wait reacquires hold -----------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
touch "$WORK/screensharingd_present"
POLL_SECONDS=0.02
MAX_POLLS=100
RELEASE_WAIT_TICKS=20
start_main_bg
if wait_for_file "$READY_FILE"; then :; else check "reattach initial hold ready" false; fi
absent_xreal
wait_for_log 'DETACH: XREAL/lid condition absent'
present_xreal
if wait_for_log 'DETACH: reacquired Screen Sharing hold'; then
  check "replug during teardown reacquires hold" true
else
  check "replug during teardown reacquires hold" false
fi
rm -f "$WORK/screensharingd_present"
wait "$MAIN_PID"
check "replug during teardown did not release RootDomain" test "$(count_lines '^release$' "$WORK/pm.log")" -eq 1
assert_eq "replug recovery runs wake twice" 2 "$(count_lines '^wake$' "$WORK/pm.log")"
assert_eq "replug recovery cleanup restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "replug recovery cleanup clears state" test ! -e "$STATE_FILE"

# --- main loop: missing prerequisites retry and attach once provisioned -----
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
rm -f "$WORK/secret/password"
POLL_SECONDS=0.02
MAX_POLLS=80
MAX_ATTACH_FAILURES=2
PREFLIGHT_RETRY_SECONDS=0
start_main_bg
wait_for_log 'preflight: Screen Sharing password'
sleep 0.1
check "preflight failure logs retry" file_has "$LOG" 'PREFLIGHT: prerequisites unavailable'
check "preflight failure does not suppress" file_lacks "$LOG" 'giving up until'
printf 'test-password\n' > "$WORK/secret/password"
chmod 600 "$WORK/secret/password"
if wait_for_log 'ATTACH: Screen Sharing auth hold active'; then
  check "late prerequisite provisioning attaches" true
else
  check "late prerequisite provisioning attaches" false
fi
wait "$MAIN_PID"
assert_eq "late provisioning cleanup restores SleepDisabled=0" 0 "$(cat "$WORK/pmset_value")"
check "late provisioning cleanup clears state" test ! -e "$STATE_FILE"

# --- main loop: replug during pending GUI logout reacquires hold -----------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
POLL_SECONDS=0.02
MAX_POLLS=0
RESTORE_RETRY_SECONDS=0
start_main_bg
if wait_for_file "$READY_FILE"; then
  check "pending cleanup-replug initial attach ready" true
else
  check "pending cleanup-replug initial attach ready" false
fi
absent_xreal
touch "$WORK/bootout_fail_once" "$WORK/replug_during_bootout"
if wait_for_log 'RESTORE: XREAL/lid active again; cancelling pending restore and reacquiring hold'; then
  check "pending restore detects replug during GUI logout" true
else
  check "pending restore detects replug during GUI logout" false
fi
if wait_for_log 'RESTORE: reacquired hold instead of restoring'; then
  check "pending restore reacquires hold after GUI logout replug" true
else
  check "pending restore reacquires hold after GUI logout replug" false
fi
check "pending cleanup-replug watcher still running" kill -0 "$MAIN_PID"
assert_eq "pending cleanup-replug runs wake twice" 2 "$(count_lines '^wake$' "$WORK/pm.log")"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

# --- main loop: lost saved state still logs out GUI session ----------------
reset_case
echo 0 > "$WORK/pmset_value"
present_xreal
set_lid_closed
set_ext 0
POLL_SECONDS=0.02
MAX_POLLS=0
start_main_bg
if wait_for_file "$READY_FILE"; then
  check "lost-state initial attach ready" true
else
  check "lost-state initial attach ready" false
fi
set_lid_open
rm -f "$STATE_FILE"
if wait_for_log 'saved state disappeared while attached'; then
  check "lost state stops attached auth hold" true
else
  check "lost state stops attached auth hold" false
fi
if wait_for_log 'SESSION: logged out xrealwake GUI session'; then
  check "lost state logs out lingering GUI session" true
else
  check "lost state logs out lingering GUI session" false
fi
check "lost state bootouts xrealwake GUI domain" file_has "$WORK/launchctl.log" '^bootout gui/598$'
check "lost state leaves no GUI session" test ! -e "$WORK/xrealwake_gui_session"
check "lost-state watcher still running" kill -0 "$MAIN_PID"
kill "$MAIN_PID" 2>/dev/null || true
wait "$MAIN_PID" 2>/dev/null || true

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -gt 0 ]; then
  echo "--- probe log ---"
  cat "$LOG" 2>/dev/null || true
  echo "--- main.err ---"
  cat "$WORK/main.err" 2>/dev/null || true
  exit 1
fi
