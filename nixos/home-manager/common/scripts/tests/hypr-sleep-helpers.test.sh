#!/usr/bin/env bash
# Tests for hypr-sleep-guard, hypr-sleep-prepare, and hypr-resume-display.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PREPARE="$SCRIPT_DIR/hypr-sleep-prepare"
RESUME="$SCRIPT_DIR/hypr-resume-display"
GUARD="$SCRIPT_DIR/hypr-sleep-guard"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hypr-sleep-helpers-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
LOG="$WORK/calls"
mkdir -p "$SHIM" "$WORK/run"
trap 'rm -rf "$WORK"' EXIT

# --- common stubs ----------------------------------------------------------
REAL_TIMEOUT=$(command -v timeout) || exit 1
export REAL_TIMEOUT
cat > "$SHIM/timeout" <<'SH'
#!/usr/bin/env bash
if [ "${TEST_REAL_TIMEOUT:-0}" = 1 ]; then
  exec "$REAL_TIMEOUT" "$@"
fi
# Ignore --kill-after and duration; log and execute the remaining command.
printf 'timeout %s\n' "$*" >> "$LOG"
while [ $# -gt 0 ]; do
  case "$1" in
    --kill-after=* | --signal=*) shift ;;
    *[smhd]) shift; break ;;
    *) break ;;
  esac
done
"$@"
SH

cat > "$SHIM/systemctl" <<'SH'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$LOG"
case "$*" in
  *"stop hypr-sleep-guard.service"*)
    rm -f "${HYPR_SLEEP_GUARD_READY}"
    [ "${TEST_SYSTEMCTL_STOP_HANG:-0}" = 1 ] && sleep 10
    exit "${TEST_SYSTEMCTL_STOP_RC:-0}"
    ;;
  *"is-active"*"hypr-sleep-guard.service"*)
    [ "${TEST_SYSTEMCTL_IS_ACTIVE_HANG:-0}" = 1 ] && sleep 10
    [ "${TEST_GUARD_ACTIVE:-0}" = 1 ] && exit 0 || exit 3
    ;;
  *"start hypr-sleep-guard.service"*)
    if [ "${TEST_GUARD_START_DELAY:-0}" != 0 ]; then
      sleep "${TEST_GUARD_START_DELAY}"
    fi
    if [ "${TEST_GUARD_START_FAIL:-0}" != 1 ]; then
      touch "${HYPR_SLEEP_GUARD_READY}"
    fi
    exit 0
    ;;
esac
exit 0
SH

cat > "$SHIM/hyprlock-session" <<'SH'
#!/usr/bin/env bash
printf 'hyprlock-session %s\n' "$*" >> "$LOG"
if [ "${TEST_TRACE_GUARD:-0}" = 1 ]; then
  if [ -e "${HYPR_SLEEP_GUARD_READY}" ]; then
    printf 'lock ready=yes\n' >> "$WORK/guard-trace"
  else
    printf 'lock ready=no\n' >> "$WORK/guard-trace"
  fi
fi
case "${TEST_LOCK_MODE:-ok}" in
  busy-once) mkdir "$WORK/first-attempt" 2>/dev/null && exit 1; exit 0 ;;
  wait)
    touch "$WORK/locking"
    while [ ! -e "$WORK/continue" ]; do sleep 0.01; done
    exit 0 ;;
  ok) exit 0 ;;
  fail) exit 1 ;;
  hang) sleep 10 ;;
esac
SH

cat > "$SHIM/yb-mode" <<'SH'
#!/usr/bin/env bash
ready=no
[ -e "${HYPR_SLEEP_GUARD_READY}" ] && ready=yes
printf 'yb-mode %s ready=%s\n' "$*" "$ready" >> "$LOG"
if [ "${TEST_TRACE_GUARD:-0}" = 1 ]; then
  if [ "$ready" = yes ]; then
    printf 'yb-mode prepare ready=yes\n' >> "$WORK/guard-trace"
  else
    printf 'yb-mode prepare ready=no\n' >> "$WORK/guard-trace"
  fi
fi
case "${TEST_YB_MODE:-ok}" in
  ok) exit 0 ;;
  fail) exit 1 ;;
  hang) sleep 10 ;;
esac
SH

cat > "$SHIM/hypr-idle-marker" <<'SH'
#!/usr/bin/env bash
printf 'hypr-idle-marker %s\n' "$*" >> "$LOG"
case "${TEST_MARKER_MODE:-ok}" in
  ok) exit 0 ;;
  fail) exit 1 ;;
  hang) sleep 10 ;;
esac
SH

cat > "$SHIM/hyprctl" <<'SH'
#!/usr/bin/env bash
printf 'hyprctl %s\n' "$*" >> "$LOG"
case "$1 ${2:-}" in
  "locked ")
    if [ "${TEST_UNLOCK_DURING_LAYOUT:-0}" = 1 ] && grep -q '^yb-mode resume-sleep' "$LOG"; then
      echo false
      exit 0
    fi
    echo "${TEST_LOCKED:-true}"
    exit "${TEST_QUERY_RC:-0}" ;;
  "monitors -j")
    if [ "${TEST_HYPRCTL_MONITORS_HANG:-0}" = 1 ]; then sleep 10; fi
    if [ "${TEST_HYPRCTL_MONITORS_FAIL:-0}" = 1 ]; then exit 1; fi
    if [ -n "${TEST_HYPRCTL_MONITORS_DELAY:-}" ]; then sleep "$TEST_HYPRCTL_MONITORS_DELAY"; fi
    cat "$TEST_MONITORS_JSON"
    ;;
  "dispatch "*)
    exit "${TEST_HYPRCTL_DISPATCH_RC:-0}"
    ;;
esac
exit 0
SH

cat > "$SHIM/systemd-inhibit" <<'SH'
#!/usr/bin/env bash
printf 'systemd-inhibit %s\n' "$*" >> "$LOG"
if [ -n "${TEST_INHIBIT_PID_FILE:-}" ]; then
  printf '%s\n' "$$" > "$TEST_INHIBIT_PID_FILE"
fi
if [ -n "${TEST_INHIBIT_BARRIER:-}" ]; then
  while [ ! -e "$TEST_INHIBIT_BARRIER" ]; do sleep 0.01; done
fi
while [ $# -gt 0 ]; do
  case "$1" in
    --what=* | --mode=* | --who=* | --why=*) shift ;;
    *) break ;;
  esac
done
exec "$@"
SH
chmod +x "$SHIM"/*
export PATH="$SHIM:$PATH"
export LOG
export WORK
export XDG_RUNTIME_DIR="$WORK/run"
export RUN="$WORK/run"
export HYPR_RESUME_LID_STATE="$WORK/lid"
set_lid() { printf 'state: %s\n' "$1" > "$HYPR_RESUME_LID_STATE"; }
export HYPR_SLEEP_GUARD_READY="$WORK/run/hypr-sleep-guard.ready"
export HYPR_SLEEP_GUARD_INHIBIT="systemd-inhibit"
export TEST_MONITORS_JSON="$WORK/monitors.json"
printf '[]\n' > "$TEST_MONITORS_JSON"
set_lid open

FAIL=0
check() {
  local label=$1
  shift
  if "$@"; then printf 'PASS %s\n' "$label"; else printf 'FAIL %s\n' "$label"; FAIL=1; fi
}
set_monitors() {
  printf '%s\n' "$1" > "$TEST_MONITORS_JSON"
}
reset_log() { : > "$LOG"; : > "$WORK/guard-trace"; }
events() { sed '/^timeout /d' "$LOG"; }

# --- guard: takes delay sleep inhibitor and marks ready only once running ---
reset_log
rm -f "$HYPR_SLEEP_GUARD_READY" "$WORK/inhibit-barrier" "$WORK/inhibitor.pid"
TEST_INHIBIT_BARRIER="$WORK/inhibit-barrier" \
  TEST_INHIBIT_PID_FILE="$WORK/inhibitor.pid" \
  bash "$GUARD" >/dev/null 2>&1 &
GPID=$!
for _ in {1..100}; do grep -q '^systemd-inhibit ' "$LOG" && break; sleep 0.01; done
sleep 0.05
check "guard blocks before ready until inhibitor acquired" test ! -e "$HYPR_SLEEP_GUARD_READY"
check "guard started inhibitor shim" grep -q '^systemd-inhibit ' "$LOG"
touch "$WORK/inhibit-barrier"
for _ in {1..100}; do [ -e "$HYPR_SLEEP_GUARD_READY" ] && break; sleep 0.01; done
check "guard creates ready file after inhibitor acquired" test -e "$HYPR_SLEEP_GUARD_READY"
check "guard uses logind delay sleep inhibitor" grep -Fq -- '--what=sleep --mode=delay' "$LOG"
kill "$GPID" 2>/dev/null || true
wait "$GPID" 2>/dev/null
guard_rc=$?
check "guard exits cleanly on TERM" test "$guard_rc" -eq 0
if [ -s "$WORK/inhibitor.pid" ]; then
  inhibitor_pid=$(cat "$WORK/inhibitor.pid")
  check "guard reaps inhibitor child" bash -c "! kill -0 '$inhibitor_pid' 2>/dev/null"
else
  check "guard reaps inhibitor child" false
fi
rm -f "$HYPR_SLEEP_GUARD_READY"

# --- prepare: lock then panel prep then release guard, in order -------------
set_lid closed
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
TEST_TRACE_GUARD=1 bash "$PREPARE" >/dev/null 2>&1
check "prepare locks first" bash -c "grep -n '^hyprlock-session start' '$LOG' | head -1"
check "prepare runs yb-mode prepare-sleep" grep -Fq 'yb-mode prepare-sleep' "$LOG"
check "prepare runs lock before panel prep" bash -c "
  lock=\$(grep -n 'hyprlock-session start' '$LOG' | head -1 | cut -d: -f1)
  prep=\$(grep -n 'yb-mode prepare-sleep' '$LOG' | head -1 | cut -d: -f1)
  [ -n \"\$lock\" ] && [ -n \"\$prep\" ] && [ \"\$lock\" -lt \"\$prep\" ]"
check "lock runs while guard held" grep -Fq 'lock ready=yes' "$WORK/guard-trace"
check "panel prep runs while guard held" grep -Fq 'yb-mode prepare ready=yes' "$WORK/guard-trace"
check "prepare stops guard after lock and prep" bash -c "
  lock=\$(grep -n 'hyprlock-session start' '$LOG' | head -1 | cut -d: -f1)
  prep=\$(grep -n 'yb-mode prepare-sleep' '$LOG' | head -1 | cut -d: -f1)
  stop=\$(grep -n 'systemctl --user stop hypr-sleep-guard.service' '$LOG' | head -1 | cut -d: -f1)
  [ -n \"\$lock\" ] && [ -n \"\$prep\" ] && [ -n \"\$stop\" ] && [ \"\$lock\" -lt \"\$stop\" ] && [ \"\$prep\" -lt \"\$stop\" ]"
check "guard stop released ready state" test ! -e "$HYPR_SLEEP_GUARD_READY"
check "prepare uses bounded timeouts" grep -Fq 'timeout --kill-after=0.2s 1.5s hyprlock-session start' "$LOG"
check "prepare clears idle markers before guard stop" bash -c "
  marker=\$(grep -n 'hypr-idle-marker clear' '$LOG' | head -1 | cut -d: -f1)
  stop=\$(grep -n 'systemctl --user stop hypr-sleep-guard.service' '$LOG' | head -1 | cut -d: -f1)
  [ -n \"\$marker\" ] && [ -n \"\$stop\" ] && [ \"\$marker\" -lt \"\$stop\" ]"
check "prepare bounds marker clear" grep -Fq 'timeout --kill-after=0.2s 0.2s hypr-idle-marker clear' "$LOG"
check "prepare bounds guard stop" grep -Fq 'timeout --kill-after=0.2s 0.5s systemctl --user stop hypr-sleep-guard.service' "$LOG"

# --- prepare: failure still releases guard ---------------------------------
set_lid closed
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
TEST_LOCK_MODE=fail TEST_YB_MODE=hang TEST_MARKER_MODE=fail HYPR_SLEEP_PREP_TIMEOUT=0.05s \
  HYPR_SLEEP_LOCK_TIMEOUT=0.05s HYPR_SLEEP_STOP_TIMEOUT=0.05s bash "$PREPARE" >/dev/null 2>&1
check "failed lock still runs prepare" grep -Fq 'yb-mode prepare-sleep' "$LOG"
check "failed marker clear still runs prepare" grep -Fq 'hypr-idle-marker clear' "$LOG"
check "failed lock still releases guard" grep -Fq 'systemctl --user stop hypr-sleep-guard.service' "$LOG"
check "failed lock still clears ready state" test ! -e "$HYPR_SLEEP_GUARD_READY"
check "failed lock requests emergency blanking" grep -Fq "hl.dsp.dpms({ action = 'off' })" "$LOG"

# --- cumulative timeout path: all commands hang, guard still released ------
set_lid closed
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
start_ns=$(date +%s%N)
TEST_REAL_TIMEOUT=1 TEST_LOCK_MODE=hang TEST_YB_MODE=hang TEST_MARKER_MODE=hang TEST_SYSTEMCTL_STOP_HANG=1 \
  HYPR_SLEEP_LOCK_TIMEOUT=0.05s HYPR_SLEEP_PREP_TIMEOUT=0.05s HYPR_SLEEP_MARKER_TIMEOUT=0.05s HYPR_SLEEP_STOP_TIMEOUT=0.05s \
  bash "$PREPARE" >/dev/null 2>&1
end_ns=$(date +%s%N)
elapsed_ms=$(( (end_ns - start_ns) / 1000000 ))
check "cumulative timeout releases guard" grep -Fq 'systemctl --user stop hypr-sleep-guard.service' "$LOG"
check "cumulative timeout clears ready state" test ! -e "$HYPR_SLEEP_GUARD_READY"
check "cumulative timeout stays bounded" test "$elapsed_ms" -lt 2500
check "default budget stays under logind deadline" bash -c '
  grep -Eq "HYPR_SLEEP_LOCK_TIMEOUT:-1\.5s" "'$PREPARE'" &&
  grep -Eq "HYPR_SLEEP_PREP_TIMEOUT:-1\.0s" "'$PREPARE'" &&
  grep -Eq "HYPR_SLEEP_MARKER_TIMEOUT:-0\.2s" "'$PREPARE'" &&
  grep -Eq "HYPR_SLEEP_STOP_TIMEOUT:-0\.5s" "'$PREPARE'" &&
  grep -Eq "HYPR_SLEEP_KILL_AFTER:-0\.2s" "'$PREPARE'"'

# --- suspend lock and idle wake share one display gate ---------------------
set_lid open
no_wake() { ! grep -q '^hyprctl dispatch .*dpms.*on' "$LOG"; }
reset_log
TEST_LOCK_MODE=fail TEST_LOCKED=false bash "$RESUME" >/dev/null 2>&1
check "idle callback cannot wake during failed preparation" no_wake
reset_log
TEST_LOCK_MODE=fail TEST_LOCKED=false bash "$RESUME" --after-sleep >/dev/null 2>&1
check "failed lock fails resume" test "$?" -ne 0
check "failed lock keeps displays off" no_wake
check "failed lock retries are bounded" test "$(grep -c '^hyprlock-session start' "$LOG")" -eq 2
reset_log
TEST_LOCKED=false bash "$RESUME" >/dev/null 2>&1
check "successful start without lock confirmation still blocks idle wake" no_wake
reset_log
TEST_QUERY_RC=1 bash "$RESUME" --after-sleep >/dev/null 2>&1
check "failed compositor query cannot authorize display wake" no_wake
reset_log
TEST_LOCK_MODE=busy-once bash "$RESUME" >/dev/null 2>&1
check "later wake retries a contended start" test "$(grep -c '^hyprlock-session start' "$LOG")" -eq 2
check "recovered wake confirms lock before layout and dispatch" bash -c '
  grep -E "^(hyprctl locked|yb-mode resume|hyprctl dispatch)" "$LOG" |
    awk "/locked/ {locked=1} /resume|dispatch/ && !locked {bad=1} /dispatch/ {n++} END {exit bad || n!=1}"'
reset_log
TEST_LOCK_MODE=fail TEST_LOCKED=false bash "$RESUME" >/dev/null 2>&1
check "ordinary idle wake still works without locking" grep -q '^hyprctl dispatch .*dpms.*on' "$LOG"
check "idle wake does not initiate a new lock" bash -c '! grep -q "^hyprlock-session" "$LOG"'
reset_log
TEST_REAL_TIMEOUT=1 HYPR_RESUME_LOCK_TIMEOUT=0.1s TEST_LOCK_MODE=hang TEST_LOCKED=false \
  bash "$RESUME" --after-sleep >/dev/null 2>&1
check "actual resume without a marker blocks on timed-out lock" no_wake
reset_log
TEST_LOCK_MODE="wait" bash "$RESUME" --after-sleep >/dev/null 2>&1 &
wake_pid=$!
for _ in {1..100}; do [ -e "$WORK/locking" ] && break; sleep 0.01; done
check "actual resume starts recovery" test -e "$WORK/locking"
TEST_LOCK_MODE=fail TEST_LOCKED=false bash "$RESUME" >/dev/null 2>&1
check "concurrent idle wake waits for actual resume" no_wake
touch "$WORK/continue"
wait "$wake_pid"
check "delayed success restores display once" test "$(grep -c '^hyprctl dispatch .*dpms.*on' "$LOG")" -eq 1
reset_log
TEST_UNLOCK_DURING_LAYOUT=1 bash "$RESUME" --after-sleep >/dev/null 2>&1
check "confirmation lost during layout leaves display off" no_wake
reset_log
TEST_LOCK_MODE=fail TEST_LOCKED=false bash "$RESUME" >/dev/null 2>&1
check "idle cannot bypass failed final confirmation" no_wake
bash "$RESUME" --after-sleep >/dev/null 2>&1
reset_log
(
  exec 7>"$RUN/hypr-display-wake.lock"
  flock -n 7 || exit 1
  # A previous idle callback may own the display mutex when resume fires.
  # The suspend gate must be visible even before the resume gets that mutex.
  bash "$RESUME" --after-sleep 7>&- >/dev/null 2>&1 &
  waiting=$!
  for _ in {1..100}; do [ -e "$RUN/hypr-suspend-lock.retry" ] && break; sleep 0.01; done
  rc=0
  [ -e "$RUN/hypr-suspend-lock.retry" ] || rc=1
  exec 7>&-
  wait "$waiting" || exit 1
  exit "$rc"
)
check "missing suspend gate is repaired before waiting on a busy display" test "$?" -eq 0

reset_log
rm -f "$WORK/locking" "$WORK/continue"
TEST_LOCK_MODE="wait" bash "$RESUME" --after-sleep >/dev/null 2>&1 &
wake_pid=$!
for _ in {1..100}; do [ -e "$WORK/locking" ] && break; sleep 0.01; done
check "first recovery owns display" test -e "$WORK/locking"
bash "$PREPARE" >/dev/null 2>&1
HYPR_RESUME_MUTEX_TIMEOUT=0.1 "$REAL_TIMEOUT" 2s bash "$RESUME" --after-sleep >/dev/null 2>&1
check "second resume times out independently" test "$?" -eq 1
check "second resume rearms guard despite contention" test -e "$HYPR_SLEEP_GUARD_READY"
check "contended resume did not run recovery concurrently with first owner" \
  test "$(grep -c '^hyprlock-session start' "$LOG")" -eq 2 # one resume plus prepare
touch "$WORK/continue"
wait "$wake_pid"
check "previous recovery cannot wake for second cycle" no_wake
reset_log
TEST_LOCK_MODE=fail bash "$RESUME" >/dev/null 2>&1
check "idle can retry the timed-out cycle" grep -q '^hyprlock-session start' "$LOG"
check "idle retry still requires lock" no_wake
bash "$RESUME" >/dev/null 2>&1
check "subsequent retry restores once" test "$(grep -c '^hyprctl dispatch .*dpms.*on' "$LOG")" -eq 1

reset_log
(
  exec 7>"$RUN/hypr-display-wake.lock"
  flock -n 7 || exit 1
  HYPR_RESUME_MUTEX_TIMEOUT=2 bash "$RESUME" --after-sleep 7>&- >/dev/null 2>&1 &
  waiting=$!
  for _ in {1..100}; do [ -e "$RUN/hypr-suspend-lock.retry" ] && break; sleep 0.01; done
  queued=0
  [ -e "$RUN/hypr-suspend-lock.retry" ] && queued=1
  bash "$PREPARE" 7>&- >/dev/null 2>&1
  exec 7>&-
  wait "$waiting" && exit 1
  [ "$queued" = 1 ] && ! bash "$RESUME" >/dev/null 2>&1 && no_wake && [ -e "$RUN/hypr-suspend-lock.pending" ]
)
check "waiting resume and idle leave a later preparation intact" test "$?" -eq 0
bash "$RESUME" --after-sleep >/dev/null 2>&1

# --- resume: holds closed-lid DPMS until internal outputs disappear --------
rm -f "$HYPR_SLEEP_GUARD_READY"
set_lid closed
printf '[{"name":"eDP-2"}]' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
HYPR_RESUME_VERIFY_RETRIES=2 HYPR_RESUME_VERIFY_SLEEP=0.01 TEST_GUARD_ACTIVE=1 \
  bash "$RESUME" >/dev/null 2>&1
rc=$?
check "resume with internal active exits nonzero" test "$rc" -ne 0
check "resume with internal active does not call dpms on" bash -c "! grep -Fq 'hl.dsp.dpms' '$LOG'"

# External-only: now DPMS-on is allowed.
set_lid closed
printf '[{"name":"DP-4","description":"Nreal XREAL One Pro"}]' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
HYPR_RESUME_VERIFY_RETRIES=1 TEST_GUARD_ACTIVE=1 bash "$RESUME" >/dev/null 2>&1
check "closed lid external-only calls yb-mode resume-sleep" grep -Fq 'yb-mode resume-sleep' "$LOG"
check "closed lid external-only turns dpms on after verification" grep -Fq "hl.dsp.dpms({ action = 'on' })" "$LOG"
check "closed lid calls resume-sleep before dpms" bash -c "
  prep=\$(grep -n 'yb-mode resume-sleep' '$LOG' | head -1 | cut -d: -f1)
  dpms=\$(grep -n 'dpms' '$LOG' | head -1 | cut -d: -f1)
  [ -n \"\$prep\" ] && [ -n \"\$dpms\" ] && [ \"\$prep\" -lt \"\$dpms\" ]"

# Retry until internals vanish: daemon clears fixture between attempts.
set_lid closed
printf '[{"name":"eDP-2"}]' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
( sleep 0.05; printf '[{"name":"DP-4"}]' > "$TEST_MONITORS_JSON" ) &
HYPR_RESUME_VERIFY_RETRIES=5 HYPR_RESUME_VERIFY_SLEEP=0.05 TEST_GUARD_ACTIVE=1 \
  bash "$RESUME" >/dev/null 2>&1
check "closed lid retries until internal shutdown confirmed" grep -Fq "hl.dsp.dpms({ action = 'on' })" "$LOG"

# Malformed array entries must fail closed.
set_lid closed
printf '[{}]\n' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
HYPR_RESUME_VERIFY_RETRIES=2 HYPR_RESUME_VERIFY_SLEEP=0.01 TEST_GUARD_ACTIVE=1 \
  bash "$RESUME" >/dev/null 2>&1
rc=$?
check "malformed monitor entry exits nonzero" test "$rc" -ne 0
check "malformed monitor entry refuses dpms on" bash -c "! grep -Fq 'hl.dsp.dpms' '$LOG'"

# Invalid JSON and monitor query failure must fail closed.
printf '{not-json\n' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
HYPR_RESUME_VERIFY_RETRIES=1 TEST_GUARD_ACTIVE=1 bash "$RESUME" >/dev/null 2>&1
rc=$?
check "invalid monitor JSON exits nonzero" test "$rc" -ne 0
check "invalid monitor JSON refuses dpms on" bash -c "! grep -Fq 'hl.dsp.dpms' '$LOG'"

printf '[]\n' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
HYPR_RESUME_VERIFY_RETRIES=1 TEST_GUARD_ACTIVE=1 TEST_HYPRCTL_MONITORS_FAIL=1 \
  bash "$RESUME" >/dev/null 2>&1
rc=$?
check "monitor query failure exits nonzero" test "$rc" -ne 0
check "monitor query failure refuses dpms on" bash -c "! grep -Fq 'hl.dsp.dpms' '$LOG'"

# Hanging monitor queries are bounded by the overall verification deadline.
set_lid closed
printf '[]\n' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
start_ms=$(date +%s%3N)
TEST_REAL_TIMEOUT=1 TEST_HYPRCTL_MONITORS_HANG=1 TEST_GUARD_ACTIVE=1 \
  HYPR_RESUME_VERIFY_RETRIES=50 HYPR_RESUME_VERIFY_SLEEP=0.02 \
  HYPR_RESUME_VERIFY_DEADLINE_MS=150 HYPR_RESUME_VERIFY_QUERY_TIMEOUT=0.08s \
  HYPR_RESUME_KILL_AFTER=0.05s bash "$RESUME" >/dev/null 2>&1
rc=$?
end_ms=$(date +%s%3N)
elapsed_ms=$(( end_ms - start_ms ))
check "hanging verification exits nonzero" test "$rc" -ne 0
check "hanging verification refuses dpms on" bash -c "! grep -Fq 'hl.dsp.dpms' '$LOG'"
check "hanging verification obeys deadline" test "$elapsed_ms" -lt 1000

# A successful query that returns after the deadline must not authorize DPMS.
set_lid closed
printf '[{"name":"DP-4"}]\n' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
TEST_HYPRCTL_MONITORS_DELAY=0.12 HYPR_RESUME_VERIFY_DEADLINE_MS=50 \
  HYPR_RESUME_VERIFY_RETRIES=1 TEST_GUARD_ACTIVE=1 \
  bash "$RESUME" >/dev/null 2>&1
rc=$?
check "late verification success exits nonzero" test "$rc" -ne 0
check "late verification success refuses dpms on" bash -c "! grep -Fq 'hl.dsp.dpms' '$LOG'"

# Initial guard is-active query is bounded too.
set_lid open
printf '[{"name":"eDP-1"}]\n' > "$TEST_MONITORS_JSON"
reset_log
rm -f "$HYPR_SLEEP_GUARD_READY"
start_ms=$(date +%s%3N)
TEST_REAL_TIMEOUT=1 TEST_SYSTEMCTL_IS_ACTIVE_HANG=1 TEST_GUARD_ACTIVE=0 \
  HYPR_RESUME_GUARD_TIMEOUT=0.05s HYPR_RESUME_KILL_AFTER=0.05s \
  HYPR_RESUME_CMD_TIMEOUT=0.2s bash "$RESUME" >/dev/null 2>&1
rc=$?
end_ms=$(date +%s%3N)
elapsed_ms=$(( end_ms - start_ms ))
check "resume survives hanging is-active" test "$rc" -eq 0
check "hanging is-active is bounded" test "$elapsed_ms" -lt 1000
check "hanging is-active still restores open lid" grep -Fq 'yb-mode resume-sleep' "$LOG"
check "hanging is-active still turns dpms on" grep -Fq "hl.dsp.dpms({ action = 'on' })" "$LOG"

# Delayed guard readiness is waited for before resume-sleep.
set_lid closed
printf '[{"name":"DP-4"}]\n' > "$TEST_MONITORS_JSON"
reset_log
rm -f "$HYPR_SLEEP_GUARD_READY"
TEST_GUARD_ACTIVE=0 TEST_GUARD_START_DELAY=0.08 \
  HYPR_RESUME_VERIFY_RETRIES=1 bash "$RESUME" >/dev/null 2>&1
rc=$?
check "delayed guard rearm completes" test "$rc" -eq 0
check "resume waits for delayed guard ready before resume-sleep" \
  grep -Fq 'yb-mode resume-sleep ready=yes' "$LOG"
check "delayed guard rearm still turns dpms on" grep -Fq "hl.dsp.dpms({ action = 'on' })" "$LOG"

# Failed guard rearm logs but still completes the resume path.
set_lid open
printf '[{"name":"eDP-1"}]\n' > "$TEST_MONITORS_JSON"
reset_log
rm -f "$HYPR_SLEEP_GUARD_READY"
TEST_GUARD_ACTIVE=0 TEST_GUARD_START_FAIL=1 \
  bash "$RESUME" >/dev/null 2>"$WORK/resume.err"
rc=$?
check "failed guard rearm still completes resume" test "$rc" -eq 0
check "failed guard rearm logs readiness failure" grep -Fq 'hypr-sleep-guard not ready' "$WORK/resume.err"
check "failed guard rearm still resumes layout" grep -Fq 'yb-mode resume-sleep' "$LOG"
check "failed guard rearm still turns dpms on" grep -Fq "hl.dsp.dpms({ action = 'on' })" "$LOG"

# Lid open: restore then dpms on and start guard again when inactive.
set_lid open
printf '[{"name":"eDP-1"},{"name":"eDP-2"}]' > "$TEST_MONITORS_JSON"
reset_log
rm -f "$HYPR_SLEEP_GUARD_READY"
HYPR_RESUME_VERIFY_RETRIES=1 TEST_GUARD_ACTIVE=0 bash "$RESUME" >/dev/null 2>&1
check "lid open calls resume-sleep" grep -Fq 'yb-mode resume-sleep' "$LOG"
check "lid open turns dpms on" grep -Fq "hl.dsp.dpms({ action = 'on' })" "$LOG"
check "resume starts guard when inactive" grep -Fq 'systemctl --user start hypr-sleep-guard.service' "$LOG"

# Closed lid without yb-mode preserves the bounded fallback DPMS-on.
NO_YB="$WORK/no-yb"
mkdir -p "$NO_YB"
for cmd in hyprctl systemctl timeout; do ln -s "$SHIM/$cmd" "$NO_YB/$cmd"; done
for cmd in bash grep sleep rm date jq cat flock; do
  p=$(command -v "$cmd" 2>/dev/null || true)
  [ -n "$p" ] && ln -s "$p" "$NO_YB/$cmd"
done
set_lid closed
printf '[{"name":"DP-4"}]\n' > "$TEST_MONITORS_JSON"
reset_log
touch "$HYPR_SLEEP_GUARD_READY"
(
  export PATH="$NO_YB"
  TEST_GUARD_ACTIVE=1 bash "$RESUME" >/dev/null 2>&1
)
rc=$?
check "missing yb-mode closed-lid fallback exits cleanly" test "$rc" -eq 0
check "missing yb-mode closed-lid fallback turns dpms on" grep -Fq "hl.dsp.dpms({ action = 'on' })" "$LOG"
check "missing yb-mode fallback does not invoke yb-mode" bash -c "! grep -Fq 'yb-mode ' '$LOG'"

if [ "$FAIL" -ne 0 ]; then
  echo "hypr-sleep-helpers tests failed"
  exit 1
fi
echo "hypr-sleep-helpers tests passed"
