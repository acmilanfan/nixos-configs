#!/bin/bash
set -u

state_dir="@CI_HOME@/.cache/weekenduo-ci"
log_file="@CI_HOME@/Library/Logs/nightly-power-guard.log"
threshold="@BATTERY_MIN@"

umask 077
/bin/mkdir -p "$state_dir" "$(/usr/bin/dirname "$log_file")"
/bin/chmod 700 "$state_dir" 2>/dev/null || true

log() {
  /bin/echo "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) $*" >> "$log_file"
}

process_start() {
  LC_ALL=C /bin/ps -p "$1" -o lstart= 2>/dev/null | /usr/bin/sed 's/^ *//; s/ *$//'
}

is_owned_assertion() {
  pid="$1"
  start="$2"
  token="$3"
  [ -n "$pid" ] || return 1
  [ -n "$start" ] || return 1
  [[ "$token" =~ ^nightly-power-guard-${CI_JOB_ID}-[0-9]+-[0-9]+$ ]] || return 1
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
  /bin/kill -0 "$pid" 2>/dev/null || return 1
  current_start="$(process_start "$pid")"
  [ -n "$current_start" ] || return 2
  [ "$current_start" = "$start" ] || return 1
  args="$(/bin/ps -ww -p "$pid" -o args= 2>/dev/null)" || return 2
  [ -n "$args" ] || return 2
  case "$args" in
    *" $token /usr/bin/caffeinate") return 0 ;;
    *) return 1 ;;
  esac
}

read_pid_file() {
  pid="$(/usr/bin/sed -n 's/^pid=//p' "$pid_file" 2>/dev/null | /usr/bin/head -n 1)"
  start="$(/usr/bin/sed -n 's/^start=//p' "$pid_file" 2>/dev/null | /usr/bin/head -n 1)"
  token="$(/usr/bin/sed -n 's/^token=//p' "$pid_file" 2>/dev/null | /usr/bin/head -n 1)"
}

validate_job_id() {
  case "${CI_JOB_ID:-}" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "${#CI_JOB_ID}" -le 20 ] || return 1
  return 0
}

pid_file_for_job() {
  /bin/echo "$state_dir/nightly-power-guard-${CI_JOB_ID}.pid"
}

read_battery() {
  battery="$(/usr/bin/pmset -g batt)"
  percent="$(/bin/echo "$battery" | /usr/bin/grep -o '[0-9][0-9]*%' | /usr/bin/head -n 1 | /usr/bin/tr -d '%')"
  if /bin/echo "$battery" | /usr/bin/grep -q "AC Power"; then
    source="AC"
  else
    source="battery"
  fi
}

if [ "$#" -eq 0 ]; then
  /bin/echo "usage: $0 start|stop|status" >&2
  exit 2
fi

case "$1" in
  start)
    if ! validate_job_id; then
      /bin/echo "nightly-power-guard: CI_JOB_ID must be a numeric job id" >&2
      log "refusing start: invalid CI_JOB_ID"
      exit 1
    fi
    pid_file="$(pid_file_for_job)"
    read_battery
    percent_display="$percent"
    [ -n "$percent_display" ] || percent_display="unknown"
    if [ "$source" = "battery" ]; then
      if [ -z "$percent" ]; then
        log "refusing nightly run: cannot read battery percentage job=$CI_JOB_ID"
        /usr/bin/logger -t nightly-power-guard "refusing nightly run: cannot read battery"
        exit 1
      fi
      if [ "$percent" -lt "$threshold" ]; then
        log "refusing nightly run: battery $percent% below $threshold% job=$CI_JOB_ID"
        /usr/bin/logger -t nightly-power-guard "refusing nightly run: battery $percent% below $threshold%"
        exit 1
      fi
    fi
    if [ -f "$pid_file" ]; then
      read_pid_file
      if is_owned_assertion "$pid" "$start" "$token"; then
        log "already running pid=$pid job=$CI_JOB_ID"
        exit 0
      elif [ "$?" -eq 2 ]; then
        log "cannot inspect pid=$pid job=$CI_JOB_ID; keeping record"
        exit 1
      fi
      log "removing stale assertion record job=$CI_JOB_ID pid=${pid:-unknown}"
      /bin/rm -f "$pid_file"
    fi
    token="nightly-power-guard-${CI_JOB_ID}-$$-$(/bin/date +%s)"
    /bin/bash -c '
      child=""
      trap "kill \$child 2>/dev/null; wait \$child 2>/dev/null; exit 0" TERM INT HUP
      "$1" -imsu -t 7200 &
      child=$!
      wait "$child"
    ' "$token" "/usr/bin/caffeinate" >> "$log_file" 2>&1 &
    pid=$!
    start="$(process_start "$pid")"
    if [ -z "$start" ]; then
      /bin/kill "$pid" 2>/dev/null || true
      log "failed to start caffeinate job=$CI_JOB_ID"
      exit 1
    fi
    if ! tmp_pid="$(/usr/bin/mktemp "${pid_file}.tmp.XXXXXX")"; then
      /bin/kill "$pid" 2>/dev/null || true
      exit 1
    fi
    if ! { /bin/echo "pid=$pid" > "$tmp_pid" &&
           /bin/echo "start=$start" >> "$tmp_pid" &&
           /bin/echo "token=$token" >> "$tmp_pid" &&
           /bin/chmod 600 "$tmp_pid" &&
           [ ! -d "$pid_file" ] &&
           /bin/mv -fh "$tmp_pid" "$pid_file"; }; then
      /bin/rm -f "$tmp_pid"
      /bin/kill "$pid" 2>/dev/null || true
      log "failed to write pid file job=$CI_JOB_ID"
      exit 1
    fi
    log "started caffeinate pid=$pid job=$CI_JOB_ID source=$source battery=$percent_display%"
    ;;
  stop)
    if ! validate_job_id; then
      /bin/echo "nightly-power-guard: CI_JOB_ID must be a numeric job id" >&2
      log "refusing stop: invalid CI_JOB_ID"
      exit 1
    fi
    pid_file="$(pid_file_for_job)"
    if [ ! -f "$pid_file" ]; then
      log "no assertion to stop job=$CI_JOB_ID"
      exit 0
    fi
    read_pid_file
    if is_owned_assertion "$pid" "$start" "$token"; then
      /bin/kill "$pid" 2>/dev/null || true
      i=0
      while /bin/kill -0 "$pid" 2>/dev/null && [ "$i" -lt 5 ]; do
        /bin/sleep 1
        i=$((i + 1))
      done
      if /bin/kill -0 "$pid" 2>/dev/null; then
        log "failed to stop assertion pid=$pid job=$CI_JOB_ID"
        exit 1
      fi
      log "stopped caffeinate pid=$pid job=$CI_JOB_ID"
    elif [ "$?" -eq 2 ]; then
      log "cannot inspect pid=$pid job=$CI_JOB_ID; keeping record"
      exit 1
    else
      if [ -n "${pid:-}" ] && /bin/kill -0 "$pid" 2>/dev/null; then
        log "pid $pid is not owned by job=$CI_JOB_ID; not killing it"
      else
        log "removing stale assertion record job=$CI_JOB_ID"
      fi
    fi
    /bin/rm -f "$pid_file"
    ;;
  status)
    read_battery
    percent_display="$percent"
    [ -n "$percent_display" ] || percent_display="unknown"
    /bin/echo "source=$source battery=$percent_display% threshold=$threshold%"
    ;;
  *)
    /bin/echo "usage: $0 start|stop|status" >&2
    exit 2
    ;;
esac
