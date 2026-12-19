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

cleanup() {
  if declare -F stop_auth_hold >/dev/null 2>&1; then
    stop_auth_hold >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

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
if [ -f "$TEST_WORK/auth_delay" ]; then
  sleep "$(cat "$TEST_WORK/auth_delay" 2>/dev/null || echo 0)"
fi
printf '%s\n' "$$" > "$TEST_WORK/auth.pid"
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
cleanup_auth() {
  [ -n "$ready_file" ] && rm -f "$ready_file"
  rm -f "$TEST_WORK/auth.pid"
  echo "stopped" > "$TEST_WORK/auth.status"
  exit 0
}
trap cleanup_auth TERM
trap 'exit 0' INT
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
export XREAL_WAKE_POLL=0.02
export XREAL_WAKE_DEBOUNCE_TICKS=1
export XREAL_WAKE_RELEASE_WAIT_TICKS=4
export XREAL_WAKE_READY_WAIT_TICKS=20
export XREAL_WAKE_READY_TICK_SECONDS=0.05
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
    "$WORK"/xreal_present "$WORK"/lid_closed "$WORK"/ext_count "$WORK"/ext_fail \
    "$WORK"/screensharingd_present "$WORK"/hid_fail "$WORK"/pm_fail_wake \
    "$WORK"/pm_fail_release "$WORK"/pmset_fail_read "$WORK"/pmset_fail_set \
    "$WORK"/pmset_fail_restore "$WORK"/pmset_fail_restore_once "$WORK"/pmset_omit \
    "$WORK"/auth_reject "$WORK"/auth_delay "$WORK"/auth_exit_after "$WORK"/auth_exit_always \
    "$WORK"/screensharing_unavailable "$WORK"/fake_epoch "$WORK"/main.out "$WORK"/main.err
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
  PREFLIGHT_RETRY_SECONDS=0
  PREFLIGHT_RECOVERY_GRACE_SECONDS=30
  ATTACH_RETRY_SECONDS=0
  RESTORE_RETRY_SECONDS=0
  MAX_ATTACH_FAILURES=3
  STABLE_HOLD_SECONDS=60
  MAX_POLLS=0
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
check "retry releases xreal-pm more than once" test "$(count_lines '^release$' "$WORK/pm.log")" -ge 2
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

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -gt 0 ]; then
  echo "--- probe log ---"
  cat "$LOG" 2>/dev/null || true
  echo "--- main.err ---"
  cat "$WORK/main.err" 2>/dev/null || true
  exit 1
fi
