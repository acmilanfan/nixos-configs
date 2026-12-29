#!/bin/bash
# Root daemon run by darwin/xreal-wake.nix on mac-home.
#
# Watches for an XREAL One-series USB device (vid 0x3318 / decimal 13080).
# Plugging it into a lid-closed Mac on battery only dark-wakes macOS. While
# the lid is closed with XREAL attached, this daemon:
#   1. verifies the Screen Sharing service, helpers and sops password exist;
#   2. saves the user's SleepDisabled setting and sets disablesleep=1;
#   3. calls xreal-pm wake (RootDomain clamshell + activity tickle) and taps
#      F19 through Karabiner's virtual keyboard to request a full wake;
#   4. opens a local authenticated Screen Sharing session as xrealwake and
#      waits for explicit authentication/session readiness. screensharingd's
#      DeclareUserActivity creates UserIsActive with AppliesOnLidClose, which
#      makes powerd treat the battery + closed lid as able to sustain full wake
#      and unblank the displays (the XREAL glasses; the lid-closed internal
#      panel stays off).
#
# When the glasses unplug or the lid opens (after debounce), it stops the
# Screen Sharing client, waits for screensharingd to exit and release the
# assertion, logs out the dedicated xrealwake GUI login session and verifies
# console ownership has cleared, releases RootDomain, and restores the saved
# SleepDisabled value. The GUI logout matters even after screensharingd exits:
# a lingering xrealwake session stays the reported console user and suppresses
# Handoff/Universal Control advertising for the primary user's session.
# macOS 27 can also leave State:/Users/ConsoleUser and /dev/console ownership
# pointing at xrealwake after that off-console GUI logout. configd
# write-protects the dynamic-store key from root helpers, so the watcher logs
# that a reboot is required and keeps cleanup pending instead of pretending
# to repair it.
# If the saved value was 0, the lid is closed, no external display remains and
# XREAL did not reappear, it runs pmset sleepnow. If no-sleep was already on
# (SleepDisabled=1), that setting is preserved and sleep is not forced.
#
# The watcher monitors the authenticated hold while attached, retries lost
# holds with bounded backoff, reacquires the hold if XREAL/lid returns during
# teardown, and keeps retrying restoration if pmset or RootDomain release
# fails instead of abandoning a saved original value.
set -u

umask 077
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

# Nix replaces the @...@ placeholders with store paths. Tests override these
# and the paths below after sourcing the file.
LOG=${XREAL_WAKE_LOG:-/var/log/xreal-wake.log}
STATE_FILE=${XREAL_WAKE_STATE:-/var/db/xreal-wake.state}
PID_FILE=${XREAL_WAKE_PID_FILE:-/var/db/xreal-wake-auth.pid}
READY_FILE=${XREAL_WAKE_READY_FILE:-/var/db/xreal-wake-auth.ready}
PM_HELPER=${XREAL_WAKE_PM_HELPER:-@XREAL_PM@}
HID_TICKLE=${XREAL_WAKE_HID_TICKLE:-@XREAL_HID@}
AUTH_HELPER=${XREAL_WAKE_AUTH_HELPER:-@XREAL_AUTH@}
PASSWORD_FILE=${XREAL_WAKE_PASSWORD_FILE:-/run/secrets/xrealwake/password}
SS_USER=${XREAL_WAKE_SS_USER:-xrealwake}
SS_UID=${XREAL_WAKE_SS_UID:-@XREAL_UID@}
POLL_SECONDS=${XREAL_WAKE_POLL:-0.5}
DEBOUNCE_TICKS=${XREAL_WAKE_DEBOUNCE_TICKS:-4}
RELEASE_WAIT_TICKS=${XREAL_WAKE_RELEASE_WAIT_TICKS:-100}
SESSION_LOGOUT_WAIT_TICKS=${XREAL_WAKE_SESSION_LOGOUT_WAIT_TICKS:-100}
SESSION_CLEANUP_RETRY_SECONDS=${XREAL_WAKE_SESSION_CLEANUP_RETRY_SECONDS:-5}
READY_WAIT_TICKS=${XREAL_WAKE_READY_WAIT_TICKS:-40}
READY_TICK_SECONDS=${XREAL_WAKE_READY_TICK_SECONDS:-0.25}
PREFLIGHT_RETRY_SECONDS=${XREAL_WAKE_PREFLIGHT_RETRY_SECONDS:-5}
PREFLIGHT_RECOVERY_GRACE_SECONDS=${XREAL_WAKE_PREFLIGHT_RECOVERY_GRACE_SECONDS:-30}
ATTACH_RETRY_SECONDS=${XREAL_WAKE_ATTACH_RETRY_SECONDS:-5}
RESTORE_RETRY_SECONDS=${XREAL_WAKE_RESTORE_RETRY_SECONDS:-5}
MAX_ATTACH_FAILURES=${XREAL_WAKE_MAX_ATTACH_FAILURES:-3}
STABLE_HOLD_SECONDS=${XREAL_WAKE_STABLE_HOLD_SECONDS:-60}
MAX_POLLS=${XREAL_WAKE_MAX_POLLS:-0}
LOG_WRITES=0

log() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$*" >>"$LOG"
  LOG_WRITES=$((LOG_WRITES + 1))
  if [ $((LOG_WRITES % 50)) -eq 0 ]; then
    trim_log_if_needed
  fi
}

trim_log_if_needed() {
  local size tmp
  [ -f "$LOG" ] && [ ! -L "$LOG" ] || return 0
  size=$(stat -f %z "$LOG" 2>/dev/null || echo 0)
  [ "$size" -gt 1048576 ] || return 0
  tmp="${LOG}.trim.$$"
  if tail -c 262144 "$LOG" >"$tmp" 2>/dev/null && mv -f "$tmp" "$LOG"; then
    return 0
  fi
  rm -f "$tmp"
}

now_epoch() {
  date +%s
}

retry_delay() {
  local failures=$1 base=$2 delay=$2 i=1
  while [ "$i" -lt "$failures" ] && [ "$delay" -lt 60 ]; do
    delay=$((delay * 2))
    i=$((i + 1))
  done
  if [ "$delay" -gt 60 ]; then
    delay=60
  fi
  printf '%s\n' "$delay"
}

# Prints 0 or 1. macOS omits SleepDisabled until it is first set; match
# no-sleep's semantics and treat a successful pmset output without the key as
# 0, while still failing on pmset errors or malformed values.
sleep_disabled() {
  local out v
  if ! out=$(pmset -g 2>/dev/null); then
    return 1
  fi
  v=$(printf '%s\n' "$out" | awk '/SleepDisabled/ {print $2; exit}')
  if [ -z "$v" ]; then
    printf '0\n'
    return 0
  fi
  case "$v" in
    0 | 1)
      printf '%s\n' "$v"
      return 0
      ;;
    *) return 1 ;;
  esac
}

state_file_present() {
  [ -e "$STATE_FILE" ] || [ -L "$STATE_FILE" ]
}

# Keep the verified original available to the EXIT trap as well as main.
# Only a missing file can fall back to memory; never replace corrupt state.
hold_orig=
power_state_pending() {
  [ -n "$hold_orig" ] || state_file_present
}

original_sleep_value() {
  local saved
  if state_file_present; then
    saved=$(read_state) || return 1
    [ -z "$hold_orig" ] || [ "$saved" = "$hold_orig" ] || return 1
    printf '%s\n' "$saved"
  elif [ -n "$hold_orig" ]; then
    printf '%s\n' "$hold_orig"
  else
    return 1
  fi
}

# Prints the saved original 0/1 only if the state file is a regular file with a
# valid value; returns nonzero otherwise.
read_state() {
  local v
  [ -f "$STATE_FILE" ] || return 1
  [ -L "$STATE_FILE" ] && return 1
  v=$(tr -d '[:space:]' <"$STATE_FILE" 2>/dev/null) || return 1
  case "$v" in
    0 | 1)
      printf '%s\n' "$v"
      return 0
      ;;
    *) return 1 ;;
  esac
}

# Atomically persist the original SleepDisabled value; returns nonzero unless
# the rename succeeds and the file reads back correctly.
write_state() {
  local val=$1 tmp
  case "$val" in 0 | 1) ;; *) return 1 ;; esac
  tmp="${STATE_FILE}.tmp.$$"
  rm -f "$tmp"
  (umask 077; printf '%s\n' "$val" >"$tmp") || {
    rm -f "$tmp"
    return 1
  }
  mv -f "$tmp" "$STATE_FILE" || {
    rm -f "$tmp"
    return 1
  }
  [ "$(read_state 2>/dev/null)" = "$val" ]
}

# XREAL One-series USB vendor is 0x3318 (13080), matching xreal-cli on macOS.
xreal_present() {
  ioreg -p IOUSB -w0 -l 2>/dev/null | grep -q '"idVendor" = 13080'
}

# Prints the external-display count; fails instead of printing 0 if ioreg failed.
external_display_count() {
  local out
  out=$(ioreg -r -k SinkDeviceOUI -d 1 -w0 2>/dev/null) || return 1
  printf '%s\n' "$out" | awk '/^\+-o /{n++} END{print n+0}'
}

lid_closed() {
  ioreg -r -k AppleClamshellState -d 1 -w0 2>/dev/null |
    grep -q '"AppleClamshellState" = Yes'
}

# The privileged wake hold is only wanted while the lid is closed with XREAL
# attached. AC vs battery is deliberately not inspected here: the original
# verified sequence also ran on AC while the lid was closed; DC is the target.
wanted_active() {
  xreal_present && lid_closed
}

# Verify the loaded launchd job is Apple's system Screen Sharing listener before
# sending a real account password to localhost:5900. A missing/disabled service
# fails closed instead of trusting whatever local listener happens to reply.
screensharing_service_ready() {
  local info
  info=$(launchctl print system/com.apple.screensharing 2>/dev/null) || return 1
  case "$info" in
    *"/System/Library/CoreServices/RemoteManagement/screensharingd.bundle/Contents/MacOS/screensharingd"*) ;;
    *) return 1 ;;
  esac
  case "$info" in
    *"service name = vnc-server"*) ;;
    *) return 1 ;;
  esac
  return 0
}

pid_is_our_auth_helper() {
  local pid=$1 cmd uid myuid
  cmd=$(ps -p "$pid" -ww -o command= 2>/dev/null) || return 1
  case " $cmd " in
    *" $AUTH_HELPER "*) ;;
    *) return 1 ;;
  esac
  uid=$(ps -p "$pid" -o uid= 2>/dev/null | tr -d '[:space:]') || return 1
  myuid=$(id -u)
  [ "$uid" = "$myuid" ]
}

# Stops the background authenticated Screen Sharing hold client, if any. Only
# kills a PID verified to be our helper (command path and UID) so a stale PID
# cannot hit another job.
stop_auth_hold() {
  local pid="" i=0
  if [ -n "${AUTH_PID:-}" ]; then
    pid=$AUTH_PID
  elif [ -f "$PID_FILE" ] && [ ! -L "$PID_FILE" ]; then
    pid=$(tr -dc '0-9' <"$PID_FILE" 2>/dev/null | head -c 10)
  fi
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    if pid_is_our_auth_helper "$pid"; then
      local wait_ok=0
      kill "$pid" 2>/dev/null || true
      while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do
        sleep 0.1
        i=$((i + 1))
      done
      if kill -0 "$pid" 2>/dev/null; then
        if pid_is_our_auth_helper "$pid"; then
          kill -KILL "$pid" 2>/dev/null || true
          wait_ok=1
        fi
      else
        wait_ok=1
      fi
      if [ "$wait_ok" = 1 ]; then
        wait "$pid" 2>/dev/null || true
      fi
      log "SCREENSHARING: stopped auth client pid=$pid"
    else
      log "SCREENSHARING: pid $pid is not xreal-wake-auth; not killing"
    fi
  fi
  AUTH_PID=""
  rm -f "$PID_FILE" "$READY_FILE"
}

auth_hold_ready() {
  local pid
  [ -f "$PID_FILE" ] && [ ! -L "$PID_FILE" ] || return 1
  [ -f "$READY_FILE" ] && [ ! -L "$READY_FILE" ] || return 1
  grep -qx 'ready' "$READY_FILE" 2>/dev/null || return 1
  pid=$(tr -dc '0-9' <"$PID_FILE" 2>/dev/null | head -c 10)
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null
}

# Print present, absent, or unknown for xrealwake's GUI login domain. Only
# positive presence or macOS's explicit missing-domain results (112/125) are
# trusted; permission or other launchctl errors keep cleanup pending.
gui_session_state() {
  local out rc
  out=$(launchctl print "gui/$SS_UID" 2>&1)
  rc=$?
  if [ "$rc" = 0 ]; then
    printf 'present\n'
    return 0
  fi
  case "$out" in
    *"Could not find domain"* | *"Domain does not support specified action"*)
      printf 'absent\n'
      return 0
      ;;
  esac
  case "$rc" in
    112 | 125)
      printf 'absent\n'
      return 0
      ;;
  esac
  printf 'unknown\n'
  return 0
}

# Refuse to touch a GUI domain unless the dedicated account still uniquely
# owns the configured UID. Root bootout would otherwise remove whichever
# account currently has that UID.
dedicated_xrealwake_account_ok() {
  local users owners
  users=$(dscl . -list /Users UniqueID 2>/dev/null) || return 1
  owners=$(printf '%s\n' "$users" |
    awk -v uid="$SS_UID" '$2 == uid {print $1}')
  [ "$owners" = "$SS_USER" ]
}

console_user_uid() {
  local v
  v=$(stat -f %u /dev/console 2>/dev/null | tr -d '[:space:]') || return 1
  case "$v" in
    '' | *[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$v"
}

console_store_uid() {
  local out v
  out=$(scutil <<'EOF' 2>/dev/null
show State:/Users/ConsoleUser
EOF
) || return 1
  v=$(printf '%s\n' "$out" |
    awk '/^[[:space:]]*UID :/ {print $3; exit}')
  case "$v" in
    '' | *[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$v"
}

# Probe both console ownership sources, even if one fails, so a known stale
# value is never hidden by an unreadable peer. Sets CONSOLE_DEV_UID,
# CONSOLE_STORE_UID, and CONSOLE_OWNERSHIP_STATE (clear, stale, or unknown) in
# the caller's shell. On macOS 27 logging out an off-console Screen Sharing GUI
# session can leave both /dev/console ownership and State:/Users/ConsoleUser
# pointing at the hidden account even after its GUI domain is gone. configd
# write-protects that dynamic-store key from root helpers, so the watcher can
# detect and report the stale state, but clearing it requires a reboot.
console_ownership_check() {
  CONSOLE_DEV_UID=$(console_user_uid 2>/dev/null) || CONSOLE_DEV_UID=unknown
  CONSOLE_STORE_UID=$(console_store_uid 2>/dev/null) || CONSOLE_STORE_UID=unknown
  if [ "$CONSOLE_DEV_UID" = "$SS_UID" ] || [ "$CONSOLE_STORE_UID" = "$SS_UID" ]; then
    CONSOLE_OWNERSHIP_STATE=stale
  elif [ "$CONSOLE_DEV_UID" = unknown ] || [ "$CONSOLE_STORE_UID" = unknown ]; then
    CONSOLE_OWNERSHIP_STATE=unknown
  else
    CONSOLE_OWNERSHIP_STATE=clear
  fi
}

log_stale_console_ownership() {
  log "ERROR: $SS_USER GUI session is absent but console ownership is still stale (/dev/console uid=${CONSOLE_DEV_UID:-unknown}, State:/Users/ConsoleUser uid=${CONSOLE_STORE_UID:-unknown}); reboot is required to clear it"
}

# Screen Sharing authenticates as xrealwake in a separate GUI login session.
# Closing the client and waiting for screensharingd to exit does not log that
# GUI session out. While it remains, macOS reports xrealwake as the console
# user and suppresses Handoff/Universal Control advertising for the primary
# user's session. Tear down only xrealwake's GUI domain. If macOS 27 leaves
# stale console ownership after that off-console logout, fail closed with an
# explicit reboot-required error; the watcher cannot legitimately write the
# protected console-user key.
logout_xrealwake_session() {
  local i=0 uid=$SS_UID state
  state=$(gui_session_state)
  case "$state" in
    absent)
      console_ownership_check
      case "$CONSOLE_OWNERSHIP_STATE" in
        clear)
          return 0
          ;;
        stale)
          log_stale_console_ownership
          return 1
          ;;
        *)
          log "ERROR: cannot read console ownership while checking $SS_USER session"
          return 1
          ;;
      esac
      ;;
    present) ;;
    *)
      log "ERROR: cannot determine whether $SS_USER GUI session exists (launchctl print gui/$uid failed)"
      return 1
      ;;
  esac
  if ! dedicated_xrealwake_account_ok; then
    log "ERROR: refusing bootout gui/$uid: UID $uid is not owned uniquely by $SS_USER"
    return 1
  fi
  log "SESSION: logging out $SS_USER GUI session (uid=$uid)"
  if ! launchctl bootout "gui/$uid" >>"$LOG" 2>&1; then
    log "ERROR: launchctl bootout gui/$uid failed"
    return 1
  fi
  while [ "$i" -lt "$SESSION_LOGOUT_WAIT_TICKS" ]; do
    state=$(gui_session_state)
    case "$state" in
      absent)
        console_ownership_check
        case "$CONSOLE_OWNERSHIP_STATE" in
          clear)
            log "SESSION: logged out $SS_USER GUI session; console ownership released"
            return 0
            ;;
          stale)
            log_stale_console_ownership
            return 1
            ;;
          *)
            log "ERROR: cannot read console ownership after $SS_USER GUI logout"
            return 1
            ;;
        esac
        ;;
      unknown)
        log "ERROR: cannot verify $SS_USER GUI domain cleanup (launchctl print gui/$uid unknown)"
        return 1
        ;;
    esac
    sleep 0.25
    i=$((i + 1))
  done
  state=$(gui_session_state)
  log "ERROR: $SS_USER GUI domain did not clear within $((SESSION_LOGOUT_WAIT_TICKS)) ticks (domain=$state)"
  return 1
}

# Fail closed before changing any power state if prerequisites are missing.
preflight_attach() {
  local ok=0 helper
  if [ ! -e "$PASSWORD_FILE" ] || [ ! -s "$PASSWORD_FILE" ] || [ ! -r "$PASSWORD_FILE" ]; then
    log "ERROR: preflight: Screen Sharing password file missing or empty: $PASSWORD_FILE"
    ok=1
  fi
  for helper in "$PM_HELPER" "$HID_TICKLE" "$AUTH_HELPER"; do
    if [ ! -x "$helper" ]; then
      log "ERROR: preflight: missing executable $helper"
      ok=1
    fi
  done
  if ! screensharing_service_ready; then
    log "ERROR: preflight: Apple Screen Sharing service is not loaded"
    ok=1
  fi
  return "$ok"
}

start_auth_hold() {
  local i=0 ready=0
  if [ ! -e "$PASSWORD_FILE" ] || [ ! -s "$PASSWORD_FILE" ]; then
    log "ERROR: Screen Sharing password file missing or empty: $PASSWORD_FILE"
    return 1
  fi
  if [ ! -x "$AUTH_HELPER" ]; then
    log "ERROR: missing executable Screen Sharing auth helper: $AUTH_HELPER"
    return 1
  fi
  if [ -L "$PID_FILE" ] || [ -L "$READY_FILE" ]; then
    log "ERROR: refusing symlink auth pid/ready file"
    return 1
  fi
  if ! screensharing_service_ready; then
    log "ERROR: Apple Screen Sharing service is not loaded; refusing auth connection"
    return 1
  fi
  stop_auth_hold
  rm -f "$READY_FILE"
  "$AUTH_HELPER" --host 127.0.0.1 --port 5900 --user "$SS_USER" \
    --hold 0 --parent-pid "$$" --ready-file "$READY_FILE" \
    <"$PASSWORD_FILE" >>"$LOG" 2>&1 &
  AUTH_PID=$!
  (umask 077; printf '%s\n' "$AUTH_PID" >"$PID_FILE") || {
    log "ERROR: could not write Screen Sharing pid file"
    stop_auth_hold
    return 1
  }
  while [ "$i" -lt "$READY_WAIT_TICKS" ]; do
    if [ -f "$READY_FILE" ] && [ ! -L "$READY_FILE" ] &&
       grep -qx 'ready' "$READY_FILE" 2>/dev/null; then
      ready=1
      break
    fi
    if ! kill -0 "$AUTH_PID" 2>/dev/null; then
      log "ERROR: Screen Sharing auth client exited before authentication completed"
      break
    fi
    sleep "$READY_TICK_SECONDS"
    i=$((i + 1))
  done
  if [ "$ready" != 1 ]; then
    log "ERROR: Screen Sharing auth client did not become ready"
    stop_auth_hold
    return 1
  fi
  if ! kill -0 "$AUTH_PID" 2>/dev/null; then
    log "ERROR: Screen Sharing auth client exited immediately after authentication"
    stop_auth_hold
    return 1
  fi
  log "SCREENSHARING: authenticated local hold pid=$AUTH_PID user=$SS_USER"
  return 0
}

screensharing_daemon_present() {
  ps ax -o comm= 2>/dev/null | grep -q '/screensharingd$'
}

# After the hold client disconnects, screensharingd exits ~15 s later (or once
# other viewers are gone), releasing UserIsActive/AppliesOnLidClose. While
# waiting, watch for XREAL/lid becoming active again so teardown does not race
# a replug. Returns 0 when absent, 2 when the active condition returned, 1 on
# timeout.
wait_screensharing_release() {
  local i=0
  while [ "$i" -lt "$RELEASE_WAIT_TICKS" ]; do
    if wanted_active; then
      log "SCREENSHARING: XREAL/lid active again during teardown wait"
      return 2
    fi
    if ! screensharing_daemon_present; then
      if [ "$i" -gt 0 ]; then
        log "SCREENSHARING: daemon exited after $((i)) quarter-seconds"
      fi
      return 0
    fi
    sleep 0.25
    i=$((i + 1))
  done
  log "WARN: screensharingd still present after $((RELEASE_WAIT_TICKS)) quarter-seconds; continuing"
  return 1
}

clear_state_file() {
  if ! rm -f "$STATE_FILE"; then
    log "ERROR: could not remove saved state $STATE_FILE"
    return 1
  fi
  if [ -e "$STATE_FILE" ] || [ -L "$STATE_FILE" ]; then
    log "ERROR: saved state $STATE_FILE still exists after removal"
    return 1
  fi
  hold_orig=
  return 0
}

# Restore pmset only; the state file stays until the caller clears it.
restore_sleep_value() {
  local orig now
  if ! orig=$(original_sleep_value); then
    log "ERROR: cannot restore SleepDisabled: missing or invalid $STATE_FILE"
    return 1
  fi
  if pmset -a disablesleep "$orig" >/dev/null 2>&1 && now=$(sleep_disabled) && [ "$now" = "$orig" ]; then
    log "RESTORE: verified SleepDisabled=$orig restored"
    return 0
  fi
  log "ERROR: could not restore SleepDisabled=$orig (now $(sleep_disabled 2>/dev/null || echo unknown)); keeping $STATE_FILE"
  return 1
}

# Release RootDomain and restore pmset, remembering completion of each step
# independently so retries never repeat work already verified. Once both are
# done, clear the saved original value so later cleanup retries cannot rewrite
# a user's subsequent no-sleep change. If removal fails, a retry only retries
# removal. The flags are dynamic-scoped from main() and reset for each hold.
restore_power_state() {
  local ok=0
  if [ "${power_release_done:-0}" = 0 ]; then
    if [ -x "$PM_HELPER" ]; then
      if "$PM_HELPER" release >>"$LOG" 2>&1; then
        power_release_done=1
      else
        log "ERROR: $PM_HELPER release failed"
        ok=1
      fi
    else
      log "ERROR: missing executable $PM_HELPER; cannot release hold"
      ok=1
    fi
  fi
  if [ "${sleep_restore_done:-0}" = 0 ]; then
    if restore_sleep_value; then
      sleep_restore_done=1
    else
      ok=1
    fi
  fi
  if [ "$ok" = 0 ]; then
    power_restore_done=1
    if ! clear_state_file; then
      log "ERROR: power state restored but saved state could not be cleared"
      ok=1
    fi
  fi
  return "$ok"
}

# Release RootDomain, restore pmset, and log out the dedicated Screen Sharing
# GUI session. Power restoration and GUI cleanup are tracked independently so
# retries only repeat whichever part is still incomplete.
restore_hold() {
  local ok=0
  if logout_xrealwake_session; then
    session_cleanup_complete=1
  else
    session_cleanup_complete=0
    ok=1
  fi
  if ! restore_power_state; then
    ok=1
  fi
  if [ "$ok" = 0 ]; then
    log "RESTORE: hold released and saved state cleared"
    return 0
  fi
  log "ERROR: restore incomplete; remaining cleanup or power restoration will be retried"
  return 1
}

rollback_attach_before_pm() {
  if restore_sleep_value; then
    power_release_done=1
    sleep_restore_done=1
    power_restore_done=1
    if clear_state_file; then
      log "ATTACH: reverted SleepDisabled and cleared state"
    else
      log "ERROR: failed to clear saved state after reverting SleepDisabled"
    fi
  else
    log "ERROR: failed to revert SleepDisabled; keeping $STATE_FILE"
  fi
}

rollback_attach_after_pm() {
  if restore_hold; then
    log "ATTACH: rolled back hold"
  else
    log "ERROR: rollback incomplete; cleanup or power restoration remains pending"
  fi
}

# Returns 0 only if the hold is active (state persisted, flag set, wake
# requested, authenticated hold ready). Reuses an existing valid state file so
# a crash/restart preserves the true original value; refuses invalid state
# instead of overwriting it.
attach() {
  local current orig info reused=0
  if ! preflight_attach; then
    return 2
  fi
  if power_state_pending; then
    if ! orig=$(original_sleep_value); then
      log "ERROR: saved SleepDisabled state is invalid, changed or symlinked; refusing to overwrite $STATE_FILE"
      return 1
    fi
    reused=1
    log "ATTACH: reusing saved original SleepDisabled=$orig from previous hold"
  else
    if ! current=$(sleep_disabled); then
      log "ERROR: cannot read valid SleepDisabled; not setting hold"
      return 1
    fi
    orig=$current
  fi
  if state_file_present; then
    [ "$(read_state)" = "$orig" ] || {
      log "ERROR: saved state changed before attaching; not setting hold"
      return 1
    }
  elif ! write_state "$orig"; then
    log "ERROR: could not persist original SleepDisabled=$orig; not setting hold"
    return 1
  fi
  hold_orig=$orig
  info=$(ioreg -p IOUSB -w0 -l 2>/dev/null |
    grep -m 1 -B 2 -A 2 '"idVendor" = 13080' | tr '\n' ';')
  power_restore_done=0
  power_release_done=0
  sleep_restore_done=0
  log "ATTACH: XREAL detected (${info:-no-usb-info}); original SleepDisabled=$orig"
  if ! pmset -a disablesleep 1 >/dev/null 2>&1; then
    log "ERROR: pmset -a disablesleep 1 failed; restoring original"
    if [ "$reused" = 1 ]; then rollback_attach_after_pm; else rollback_attach_before_pm; fi
    return 1
  fi
  current=$(sleep_disabled 2>/dev/null || echo unknown)
  log "ATTACH: disablesleep=1 now SleepDisabled=$current"
  if [ "$current" != 1 ]; then
    log "ERROR: pmset did not report SleepDisabled=1; restoring original"
    if [ "$reused" = 1 ]; then rollback_attach_after_pm; else rollback_attach_before_pm; fi
    return 1
  fi
  if ! "$PM_HELPER" wake >>"$LOG" 2>&1; then
    log "ERROR: $PM_HELPER wake failed; reverting hold"
    rollback_attach_after_pm
    return 1
  fi
  log "ATTACH: requested RootDomain wake via $PM_HELPER"
  if ! "$HID_TICKLE" >>"$LOG" 2>&1; then
    log "ERROR: $HID_TICKLE failed; reverting hold"
    rollback_attach_after_pm
    return 1
  fi
  log "ATTACH: requested full wake via $PM_HELPER wake and $HID_TICKLE (F19)"
  if ! start_auth_hold; then
    log "ERROR: could not establish authenticated Screen Sharing hold; reverting hold"
    rollback_attach_after_pm
    return 1
  fi
  power_restore_done=0
  power_release_done=0
  sleep_restore_done=0
  session_cleanup_complete=0
  sleep_orig=$orig
  log "ATTACH: Screen Sharing auth hold active"
  return 0
}

# Consume one detach decision, even when the guards inhibit forced sleep.
maybe_sleep_after_detach() {
  local orig=$1 current ext i ext_unknown usb
  sleep_orig=
  if [ "$orig" != 0 ]; then
    log "DETACH: original SleepDisabled=$orig was not 0; not forcing sleep"
    return 0
  fi
  # Give the display connector a moment to disappear before checking.
  ext_unknown=0
  i=0
  while [ "$i" -lt 6 ]; do
    if ext=$(external_display_count); then
      [ "$ext" = 0 ] && break
    else
      ext_unknown=1
    fi
    sleep 0.5
    i=$((i + 1))
  done
  if ! ext=$(external_display_count); then
    ext_unknown=1
    ext=unknown
  fi
  if ! lid_closed; then
    log "DETACH: lid open; leaving system awake"
    return 0
  fi
  # A failed USB query is not evidence that the glasses are gone.
  if ! usb=$(ioreg -p IOUSB -w0 -l 2>/dev/null); then
    log "DETACH: cannot confirm XREAL absence; not forcing sleep"
    return 0
  fi
  if [[ "$usb" == *'"idVendor" = 13080'* ]]; then
    log "DETACH: XREAL/lid active before sleep; aborting sleep"
    return 0
  fi
  if [ "$ext_unknown" = 1 ] || [ "$ext" = unknown ]; then
    log "DETACH: could not read external display count; not sleeping"
    return 0
  fi
  if [ "$ext" = 0 ]; then
    if ! current=$(sleep_disabled); then
      log "DETACH: cannot read current SleepDisabled; not forcing sleep"
      return 0
    fi
    if [ "$current" != "$orig" ]; then
      log "DETACH: SleepDisabled changed to $current (original $orig); respecting setting and not forcing sleep"
      return 0
    fi
    log "DETACH: lid closed, no external displays and XREAL absent; running pmset sleepnow"
    pmset sleepnow >/dev/null 2>&1
  else
    log "DETACH: lid closed but $ext external display(s) remain; not sleeping"
  fi
  return 0
}

# Returns 0 when fully detached/restored, 2 when XREAL/lid returned and the
# hold was reacquired during teardown, 1 when restoration remains pending.
detach() {
  local orig wait_rc session_cleanup_failed power_ok
  if ! orig=$(original_sleep_value); then
    log "ERROR: DETACH without a valid saved SleepDisabled; refusing to guess or sleep"
    stop_auth_hold
    session_cleanup_complete=0
    return 1
  fi
  session_cleanup_failed=0
  log "DETACH: XREAL/lid condition absent for ${DEBOUNCE_TICKS} polls; restoring"
  stop_auth_hold
  wait_screensharing_release
  wait_rc=$?
  if [ "$wait_rc" = 2 ]; then
    log "DETACH: XREAL/lid returned during teardown; reacquiring hold"
    if attach; then
      log "DETACH: reacquired Screen Sharing hold"
      return 2
    fi
    log "ERROR: reattach during teardown failed"
    if ! power_state_pending && [ "$session_cleanup_complete" = 1 ]; then
      log "DETACH: rollback already restored power state"
      return 0
    fi
    return 1
  elif [ "$wait_rc" != 0 ]; then
    log "DETACH: proceeding without confirmed Screen Sharing assertion release"
  fi
  if wanted_active; then
    log "DETACH: XREAL/lid active again before restore; reacquiring hold"
    if attach; then
      log "DETACH: reacquired Screen Sharing hold"
      return 2
    fi
    log "ERROR: reattach before restore failed"
    if ! power_state_pending && [ "$session_cleanup_complete" = 1 ]; then
      log "DETACH: rollback already restored power state"
      return 0
    fi
    return 1
  fi
  if logout_xrealwake_session; then
    session_cleanup_failed=0
    session_cleanup_complete=1
  else
    session_cleanup_failed=1
    session_cleanup_complete=0
  fi
  if wanted_active; then
    log "DETACH: XREAL/lid active again during GUI session cleanup"
    if [ "$session_cleanup_failed" = 0 ]; then
      log "DETACH: reacquiring hold after successful GUI cleanup"
      if attach; then
        log "DETACH: reacquired Screen Sharing hold"
        return 2
      fi
      log "ERROR: reattach during GUI session cleanup failed"
      if ! power_state_pending && [ "$session_cleanup_complete" = 1 ]; then
        log "DETACH: rollback already restored power state"
        return 0
      fi
      return 1
    fi
    log "ERROR: not reacquiring hold while GUI session cleanup is incomplete"
  fi
  power_ok=0
  if ! restore_power_state; then
    power_ok=1
  fi
  if [ "$power_ok" = 0 ] && [ "$session_cleanup_failed" = 0 ]; then
    log "RESTORE: hold released and saved state cleared"
    maybe_sleep_after_detach "$orig"
    return 0
  fi
  if [ "$session_cleanup_failed" != 0 ]; then
    log "ERROR: GUI session cleanup failed; holding attachment until cleanup succeeds"
  fi
  if [ "$power_ok" != 0 ]; then
    log "ERROR: restore incomplete; power restoration remains pending"
  fi
  return 1
}

CLEANED=0
cleanup() {
  [ "$CLEANED" = 1 ] && return 0
  CLEANED=1
  log "EXIT: stopping probe"
  stop_auth_hold
  if power_state_pending; then
    local ok=0
    # Restore power before the potentially slow GUI logout wait so launchd's
    # exit timeout cannot kill cleanup after changing power settings.
    if ! restore_power_state; then
      ok=1
    fi
    if ! logout_xrealwake_session; then
      ok=1
    fi
    if [ "$ok" = 0 ]; then
      log "RESTORE: hold released and saved state cleared"
    else
      log "ERROR: EXIT restore incomplete"
    fi
  elif ! logout_xrealwake_session; then
    log "ERROR: EXIT GUI session cleanup failed"
  fi
}

main() {
  local current state_orig present lid wanted poll_count attached restore_pending suppressed
  local attach_failures prereq_failures restore_failures missing_ticks
  local next_attach next_restore now rc delay p hold_ready_since arc
  local prereq_restore recovery_started_since sleep_orig
  local session_cleanup_complete session_cleanup_failures next_session_cleanup
  local power_ok power_restore_done power_release_done sleep_restore_done

  for p in "$LOG" "$STATE_FILE" "$PID_FILE" "$READY_FILE"; do
    if [ -L "$p" ]; then
      echo "xreal-wake-probe: refusing symlink path: $p" >&2
      exit 1
    fi
  done
  for p in "${LOG%/*}" "${STATE_FILE%/*}" "${PID_FILE%/*}" "${READY_FILE%/*}"; do
    if [ -L "$p" ]; then
      echo "xreal-wake-probe: refusing symlink directory: $p" >&2
      exit 1
    fi
  done

  if [ -e "$LOG" ]; then
    if [ ! -f "$LOG" ]; then
      echo "xreal-wake-probe: log path is not a regular file: $LOG" >&2
      exit 1
    fi
    if ! chmod 600 "$LOG"; then
      echo "xreal-wake-probe: could not restrict log permissions: $LOG" >&2
      exit 1
    fi
  fi

  CLEANED=0
  trap cleanup EXIT
  trap 'log "TERM received"; exit 0' TERM
  trap 'log "INT received"; exit 0' INT

  trim_log_if_needed
  log "starting: pid=$$ poll=${POLL_SECONDS}s debounce=${DEBOUNCE_TICKS} state=$STATE_FILE"
  stop_auth_hold
  current=$(sleep_disabled 2>/dev/null || echo unknown)
  state_orig=none
  hold_orig=
  if state_file_present; then
    if state_orig=$(read_state 2>/dev/null); then
      hold_orig=$state_orig
    else
      state_orig=invalid
    fi
  fi
  present=0
  xreal_present && present=1
  lid=0
  lid_closed && lid=1
  log "startup: xreal=$([ "$present" = 1 ] && echo yes || echo no) lid_closed=$([ "$lid" = 1 ] && echo yes || echo no) SleepDisabled=$current state=$state_orig"

  attached=0
  restore_pending=0
  # A rollback may finish power restoration before unplug or GUI cleanup.
  # Keep the sleep decision separate from ownership of the power setting.
  sleep_orig=$hold_orig
  power_restore_done=0
  power_release_done=0
  sleep_restore_done=0
  suppressed=0
  attach_failures=0
  prereq_failures=0
  restore_failures=0
  missing_ticks=0
  next_attach=0
  next_restore=0
  hold_ready_since=0
  prereq_restore=0
  recovery_started_since=0
  session_cleanup_complete=0
  session_cleanup_failures=0
  next_session_cleanup=0
  poll_count=0

  while :; do
    poll_count=$((poll_count + 1))
    now=$(now_epoch)
    present=0
    xreal_present && present=1
    lid=0
    lid_closed && lid=1
    wanted=0
    if [ "$present" = 1 ] && [ "$lid" = 1 ]; then
      wanted=1
    fi
    if [ "$session_cleanup_complete" = 0 ] && [ "$attached" = 0 ] &&
       [ "$now" -ge "$next_session_cleanup" ]; then
      if logout_xrealwake_session; then
        session_cleanup_complete=1
        session_cleanup_failures=0
        next_session_cleanup=0
        if [ "$restore_pending" = 1 ]; then
          next_restore=$now
        fi
      else
        session_cleanup_complete=0
        session_cleanup_failures=$((session_cleanup_failures + 1))
        delay=$(retry_delay "$session_cleanup_failures" "$SESSION_CLEANUP_RETRY_SECONDS")
        next_session_cleanup=$((now + delay))
        log "SESSION: cleanup failed; retrying in ${delay}s"
      fi
      # The logout may wait tens of seconds; do not act on pre-cleanup state.
      now=$(now_epoch)
      present=0
      xreal_present && present=1
      lid=0
      lid_closed && lid=1
      wanted=0
      if [ "$present" = 1 ] && [ "$lid" = 1 ]; then
        wanted=1
      fi
    fi
    # Count absence during recovery and suppression too. A single missing
    # poll must not replenish the budget or cancel a retry deadline.
    if [ "$wanted" = 1 ]; then
      missing_ticks=0
    else
      missing_ticks=$((missing_ticks + 1))
    fi
    if [ "$missing_ticks" -eq "$DEBOUNCE_TICKS" ]; then
      attach_failures=0
      prereq_failures=0
      next_attach=0
      suppressed=0
      prereq_restore=0
      recovery_started_since=0
    fi

    if [ "$restore_pending" = 1 ]; then
      if [ "$wanted" = 1 ] && [ "$session_cleanup_complete" = 1 ] &&
         [ "$suppressed" = 0 ] && [ "$prereq_restore" = 0 ]; then
        if [ "$recovery_started_since" -ne 0 ] &&
           [ "$now" -ge $((recovery_started_since + PREFLIGHT_RECOVERY_GRACE_SECONDS)) ]; then
          log "RESTORE: prerequisites unavailable beyond grace; restoring power and continuing prerequisite checks"
          prereq_restore=1
          next_restore=$now
          restore_failures=0
        elif [ "$now" -ge "$next_attach" ]; then
          if ! preflight_attach; then
            prereq_failures=$((prereq_failures + 1))
            if [ "$recovery_started_since" = 0 ]; then
              recovery_started_since=$now
            fi
            delay=$(retry_delay "$prereq_failures" "$PREFLIGHT_RETRY_SECONDS")
            next_attach=$((now + delay))
            log "RESTORE: prerequisites unavailable; rechecking in ${delay}s"
          else
            prereq_failures=0
            recovery_started_since=0
            log "RESTORE: XREAL/lid active again; cancelling pending restore and reacquiring hold"
            attach
            arc=$?
            if [ "$arc" = 0 ]; then
              restore_pending=0
              attached=1
              restore_failures=0
              next_restore=0
              hold_ready_since=0
              prereq_restore=0
              recovery_started_since=0
              log "RESTORE: reacquired hold instead of restoring"
            elif [ "$arc" = 2 ]; then
              prereq_failures=$((prereq_failures + 1))
              recovery_started_since=$now
              delay=$(retry_delay "$prereq_failures" "$PREFLIGHT_RETRY_SECONDS")
              next_attach=$((now + delay))
              log "RESTORE: prerequisites disappeared; rechecking in ${delay}s"
            else
              attach_failures=$((attach_failures + 1))
              delay=$(retry_delay "$attach_failures" "$ATTACH_RETRY_SECONDS")
              next_attach=$((now + delay))
              if power_state_pending; then
                restore_pending=1
                restore_failures=$((restore_failures + 1))
                delay=$(retry_delay "$restore_failures" "$RESTORE_RETRY_SECONDS")
                next_restore=$((now + delay))
                log "ERROR: reattach failed with saved state; restoration still pending (retry ${delay}s)"
              elif [ "$session_cleanup_complete" = 1 ]; then
                restore_pending=0
                attached=0
                restore_failures=0
                next_restore=0
                log "ERROR: reattach failed; retrying in ${delay}s"
              else
                restore_pending=1
                restore_failures=$((restore_failures + 1))
                delay=$(retry_delay "$restore_failures" "$RESTORE_RETRY_SECONDS")
                next_restore=$((now + delay))
                log "ERROR: reattach failed and GUI session cleanup is pending; retrying in ${delay}s"
              fi
              if [ "$attach_failures" -ge "$MAX_ATTACH_FAILURES" ]; then
                suppressed=1
                log "RESTORE: repeated failures; giving up until XREAL unplugs or lid opens"
              fi
            fi
          fi
        fi
      elif [ "$now" -ge "$next_restore" ]; then
        power_ok=0
        if [ "${power_restore_done:-0}" = 1 ] && ! power_state_pending; then
          :
        elif ! restore_power_state; then
          power_ok=1
        fi
        if [ "$power_ok" = 0 ] && [ "$session_cleanup_complete" = 1 ]; then
          restore_pending=0
          attached=0
          restore_failures=0
          prereq_failures=0
          next_restore=0
          if [ "$prereq_restore" = 1 ]; then
            prereq_restore=0
            suppressed=0
          fi
          recovery_started_since=0
          log "RESTORE: pending hold restored and cleared"
        else
          if [ "$session_cleanup_complete" != 1 ]; then
            log "ERROR: RESTORE: GUI session cleanup still pending; power restoration will not repeat once complete"
          fi
          if [ "$power_ok" != 0 ]; then
            log "ERROR: RESTORE: power restoration failed; retrying"
          fi
          restore_failures=$((restore_failures + 1))
          delay=$(retry_delay "$restore_failures" "$RESTORE_RETRY_SECONDS")
          next_restore=$((now + delay))
          log "RESTORE: still pending after failure $restore_failures; retrying in ${delay}s"
        fi
      fi
    elif [ "$attached" = 0 ]; then
      if power_state_pending; then
        if [ -z "$hold_orig" ]; then
          hold_orig=$(read_state 2>/dev/null || true)
          sleep_orig=$hold_orig
        fi
        if [ "$session_cleanup_complete" = 1 ]; then
          attached=1
          log "ERROR: found saved state without tracked hold; reconciling"
        else
          restore_pending=1
          next_restore=$now
          log "ERROR: saved state present but GUI session cleanup is incomplete; blocking reattach"
        fi
      elif [ "$wanted" = 1 ] && [ "$suppressed" = 0 ] &&
           [ "$session_cleanup_complete" = 1 ] && [ "$now" -ge "$next_attach" ]; then
        attach
        arc=$?
        if [ "$arc" = 0 ]; then
          prereq_failures=0
          attached=1
          hold_ready_since=0
          next_attach=0
          recovery_started_since=0
          prereq_restore=0
        elif [ "$arc" = 2 ]; then
          prereq_failures=$((prereq_failures + 1))
          delay=$(retry_delay "$prereq_failures" "$PREFLIGHT_RETRY_SECONDS")
          next_attach=$((now + delay))
          log "PREFLIGHT: prerequisites unavailable; checking again in ${delay}s"
        else
          prereq_failures=0
          attach_failures=$((attach_failures + 1))
          if power_state_pending; then
            restore_pending=1
            sleep_orig=$hold_orig
            next_restore=$now
            restore_failures=0
            log "ERROR: attach failed with saved state present; restoring power state"
            if [ "$attach_failures" -ge "$MAX_ATTACH_FAILURES" ]; then
              suppressed=1
            fi
          else
            delay=$(retry_delay "$attach_failures" "$ATTACH_RETRY_SECONDS")
            next_attach=$((now + delay))
            log "ATTACH: attempt $attach_failures failed; retrying in ${delay}s"
            if [ "$attach_failures" -ge "$MAX_ATTACH_FAILURES" ]; then
              suppressed=1
              log "ATTACH: giving up until XREAL unplugs or lid opens"
            fi
          fi
        fi
      fi
    else
      if ! state_file_present; then
        log "ERROR: saved state disappeared while attached; stopping auth hold"
        stop_auth_hold
        attached=0
        hold_ready_since=0
        session_cleanup_complete=0
        next_session_cleanup=0
        restore_pending=1
        next_restore=$now
      elif [ "$wanted" = 1 ]; then
        if auth_hold_ready; then
          recovery_started_since=0
          if [ "$hold_ready_since" = 0 ]; then
            hold_ready_since=$now
          fi
          if [ "$STABLE_HOLD_SECONDS" -le 0 ] ||
             [ $((now - hold_ready_since)) -ge "$STABLE_HOLD_SECONDS" ]; then
            if [ "$attach_failures" != 0 ]; then
              log "HOLD: stable authenticated hold; resetting retry budget"
            fi
            attach_failures=0
            next_attach=0
          fi
        else
          hold_ready_since=0
          if [ "$suppressed" = 0 ]; then
            if [ "$recovery_started_since" -ne 0 ] &&
               [ "$now" -ge $((recovery_started_since + PREFLIGHT_RECOVERY_GRACE_SECONDS)) ]; then
              log "HOLD: prerequisites unavailable beyond grace; restoring power and continuing prerequisite checks"
              if restore_hold; then
                attached=0
                restore_pending=0
                restore_failures=0
                next_restore=0
                prereq_restore=0
                recovery_started_since=0
                hold_ready_since=0
                log "RESTORE: recovery grace restored power state"
              else
                attached=0
                restore_pending=1
                restore_failures=0
                next_restore=$now
                prereq_restore=1
                log "ERROR: recovery grace restore failed; retrying restoration"
              fi
            elif [ "$now" -ge "$next_attach" ]; then
              log "HOLD: auth hold missing; attempting recovery"
              stop_auth_hold
              if ! preflight_attach; then
                prereq_failures=$((prereq_failures + 1))
                if [ "$recovery_started_since" = 0 ]; then
                  recovery_started_since=$now
                fi
                delay=$(retry_delay "$prereq_failures" "$PREFLIGHT_RETRY_SECONDS")
                next_attach=$((now + delay))
                log "HOLD: prerequisites unavailable; rechecking in ${delay}s"
              else
                prereq_failures=0
                recovery_started_since=0
                attach_failures=$((attach_failures + 1))
                if [ "$attach_failures" -ge "$MAX_ATTACH_FAILURES" ]; then
                  suppressed=1
                  attached=0
                  session_cleanup_complete=0
                  restore_pending=1
                  next_restore=$now
                  restore_failures=0
                  log "HOLD: repeated hold loss ($attach_failures); restoring power state and suppressing until XREAL unplugs or lid opens"
                else
                  attach
                  arc=$?
                  if [ "$arc" = 0 ]; then
                    next_attach=0
                    hold_ready_since=0
                    log "HOLD: recovered authenticated hold"
                  elif [ "$arc" = 2 ]; then
                    attach_failures=$((attach_failures - 1))
                    prereq_failures=$((prereq_failures + 1))
                    recovery_started_since=$now
                    delay=$(retry_delay "$prereq_failures" "$PREFLIGHT_RETRY_SECONDS")
                    next_attach=$((now + delay))
                    log "HOLD: prerequisites disappeared; rechecking in ${delay}s"
                  else
                    if power_state_pending; then
                      attached=0
                      restore_pending=1
                      next_restore=$now
                      restore_failures=0
                      log "ERROR: recovery failed with saved state present; restoring power state"
                      if [ "$attach_failures" -ge "$MAX_ATTACH_FAILURES" ]; then
                        suppressed=1
                      fi
                    else
                      attached=0
                      delay=$(retry_delay "$attach_failures" "$ATTACH_RETRY_SECONDS")
                      next_attach=$((now + delay))
                      log "HOLD: recovery failed (attempt $attach_failures); retrying in ${delay}s"
                      if [ "$attach_failures" -ge "$MAX_ATTACH_FAILURES" ]; then
                        suppressed=1
                        log "HOLD: giving up until XREAL unplugs or lid opens"
                      fi
                    fi
                  fi
                fi
              fi
            fi
          fi
        fi
      else
        hold_ready_since=0
        if [ "$missing_ticks" -ge "$DEBOUNCE_TICKS" ] && [ "$now" -ge "$next_restore" ]; then
          detach
          rc=$?
          if [ "$rc" = 0 ]; then
            attached=0
            restore_failures=0
            next_restore=0
            attach_failures=0
            prereq_failures=0
            next_attach=0
            suppressed=0
            hold_ready_since=0
            prereq_restore=0
            recovery_started_since=0
          elif [ "$rc" = 2 ]; then
            attached=1
            missing_ticks=0
            restore_failures=0
            next_restore=0
            prereq_failures=0
            next_attach=0
            suppressed=0
            hold_ready_since=0
            prereq_restore=0
            recovery_started_since=0
          else
            attached=0
            restore_pending=1
            restore_failures=$((restore_failures + 1))
            delay=$(retry_delay "$restore_failures" "$RESTORE_RETRY_SECONDS")
            next_restore=$((now + delay))
            log "DETACH: restore failed; retrying in ${delay}s"
          fi
        fi
      fi
    fi

    if [ -n "$sleep_orig" ] && [ "$missing_ticks" -ge "$DEBOUNCE_TICKS" ] &&
       [ "$attached" = 0 ] && [ "$restore_pending" = 0 ] &&
       [ "$power_restore_done" = 1 ] && [ "$session_cleanup_complete" = 1 ]; then
      maybe_sleep_after_detach "$sleep_orig"
    fi

    if [ "$MAX_POLLS" -gt 0 ] && [ "$poll_count" -ge "$MAX_POLLS" ]; then
      break
    fi
    sleep "$POLL_SECONDS"
  done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
