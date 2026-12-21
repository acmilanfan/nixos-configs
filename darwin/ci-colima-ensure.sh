#!/bin/bash
# Verify and, when needed, restart the dedicated boxed Colima runtime for the
# weekenduo-ci GitLab runner. Production values are the defaults below; tests
# override them through the CI_* environment variables. The lifecycle
# operations hold a kernel-released flock so a killed job cannot leave a stale
# lock behind. This lock only serializes lifecycle operations; it does not wait
# for active CI jobs (drain both runners before changing the profile/stamp).
set -u

ci_home="${CI_HOME:-/Users/weekenduo-ci}"
state_dir="$ci_home/.cache/weekenduo-ci"
lock_file="$state_dir/colima-autostart.lock"
lock_timeout="${CI_COLIMA_LOCK_TIMEOUT:-180}"

umask 077
/bin/mkdir -p "$state_dir"
/bin/chmod 700 "$state_dir" 2>/dev/null || true

colima_guard() {
  set -euo pipefail

  local ci_home="${CI_HOME:-/Users/weekenduo-ci}"
  local state_dir="$ci_home/.cache/weekenduo-ci"
  local stamp="$state_dir/colima-runtime"
  local colima_link="${CI_COLIMA_BIN:-/etc/profiles/per-user/weekenduo-ci/bin/colima}"
  local docker_bin="${CI_DOCKER_BIN:-/etc/profiles/per-user/weekenduo-ci/bin/docker}"
  local docker_host="${DOCKER_HOST:-unix://$ci_home/.colima/default/docker.sock}"
  local ha_pid_file="$ci_home/.colima/_lima/colima/ha.pid"
  local poll_seconds="${CI_COLIMA_POLL_SECONDS:-1}"
  local vm_stop_wait="${CI_COLIMA_STOP_WAIT:-30}"
  local vm_start_wait="${CI_COLIMA_START_WAIT:-30}"
  local docker_wait="${CI_COLIMA_DOCKER_WAIT:-60}"

  /bin/mkdir -p "$state_dir"
  /bin/chmod 700 "$state_dir" 2>/dev/null || true

  vm_hostagent_running() {
    [ -r "$ha_pid_file" ] || return 1
    local pid args
    pid="$(/bin/cat "$ha_pid_file" 2>/dev/null || true)"
    case "$pid" in
      ''|*[!0-9]*) return 1 ;;
    esac
    args="$(/bin/ps -p "$pid" -o args= 2>/dev/null || true)"
    case "$args" in
      *hostagent*"--pidfile $ha_pid_file"*) return 0 ;;
      *) return 1 ;;
    esac
  }

  wait_hostagent_running() {
    local attempts="$1" i=0
    while [ "$i" -lt "$attempts" ]; do
      if vm_hostagent_running; then return 0; fi
      i=$((i + 1))
      if [ "$i" -lt "$attempts" ]; then /bin/sleep "$poll_seconds"; fi
    done
    vm_hostagent_running
  }

  wait_hostagent_stopped() {
    local attempts="$1" i=0
    while [ "$i" -lt "$attempts" ]; do
      if ! vm_hostagent_running; then return 0; fi
      i=$((i + 1))
      if [ "$i" -lt "$attempts" ]; then /bin/sleep "$poll_seconds"; fi
    done
    ! vm_hostagent_running
  }

  docker_ready() {
    DOCKER_HOST="$docker_host" "$docker_bin" info >/dev/null 2>&1
  }

  wait_docker_ready() {
    local attempts="$docker_wait" i=0
    while [ "$i" -lt "$attempts" ]; do
      if docker_ready; then return 0; fi
      i=$((i + 1))
      if [ "$i" -lt "$attempts" ]; then /bin/sleep "$poll_seconds"; fi
    done
    docker_ready
  }

  # Resolve and validate the mutable profile entry only after taking the
  # lifecycle lock; execute this exact path for every lifecycle command.
  local colima_real
  colima_real="$(/usr/bin/readlink -f "$colima_link" 2>/dev/null || true)"
  if [ -z "$colima_real" ] || [ ! -f "$colima_real" ] || [ ! -x "$colima_real" ]; then
    /bin/echo "weekenduo-ci: cannot resolve an executable Colima runtime from $colima_link" >&2
    return 1
  fi
  if [ ! -f "$docker_bin" ] || [ ! -x "$docker_bin" ]; then
    /bin/echo "weekenduo-ci: Docker CLI is not executable at $docker_bin" >&2
    return 1
  fi

  local recorded_runtime=""
  if [ -f "$stamp" ] && [ -r "$stamp" ]; then
    recorded_runtime="$(/bin/cat "$stamp" 2>/dev/null || true)"
  fi

  # Lima's hostagent pidfile is the lower-level VM existence check. colima
  # status may fail while the VM is still running, so it cannot decide whether
  # a stale VM needs stopping.
  local vm_running=false
  if vm_hostagent_running; then vm_running=true; fi

  if [ "$vm_running" = "true" ] && [ "$recorded_runtime" = "$colima_real" ]; then
    if "$colima_real" status >/dev/null 2>&1; then
      if wait_docker_ready; then
        return 0
      fi
      /bin/echo "weekenduo-ci: Colima status succeeded but Docker is not ready via $docker_host" >&2
      return 1
    fi
    /bin/echo "weekenduo-ci: Lima hostagent is running for recorded runtime $colima_real, but colima status failed; refusing a no-op start or stamp update" >&2
    return 1
  fi

  # Invalidate the old stamp before attempting recovery so a failed attempt
  # can never leave a stamp that certifies the previous start.
  if [ -f "$stamp" ]; then
    /bin/rm -f "$stamp"
  fi

  if [ "$vm_running" = "false" ]; then
    if "$colima_real" status >/dev/null 2>&1; then
      /bin/echo "weekenduo-ci: colima status reported healthy without a live Lima hostagent pidfile at $ha_pid_file; refusing ambiguous recovery" >&2
      return 1
    fi
  else
    /bin/echo "weekenduo-ci: restarting the dedicated Colima VM for runtime $colima_real" >&2
    local stop_rc=0
    "$colima_real" stop || stop_rc=$?
    if [ "$stop_rc" -ne 0 ]; then
      /bin/echo "weekenduo-ci: colima stop failed (exit $stop_rc); refusing start and stamp update" >&2
      return 1
    fi
    if ! wait_hostagent_stopped "$vm_stop_wait"; then
      /bin/echo "weekenduo-ci: colima stop returned success but the Lima hostagent is still running; refusing start and stamp update" >&2
      return 1
    fi
  fi

  if vm_hostagent_running; then
    /bin/echo "weekenduo-ci: Lima hostagent is still running before start; aborting recovery" >&2
    return 1
  fi

  local start_rc=0
  "$colima_real" start --cpu 8 --memory 16 --disk 60 --activate=false || start_rc=$?
  if [ "$start_rc" -ne 0 ]; then
    /bin/echo "weekenduo-ci: colima start failed (exit $start_rc); no runtime stamp recorded" >&2
    return 1
  fi
  if ! wait_hostagent_running "$vm_start_wait"; then
    /bin/echo "weekenduo-ci: colima start returned success but no Lima hostagent is running for $ha_pid_file; no runtime stamp recorded" >&2
    return 1
  fi
  if ! "$colima_real" status >/dev/null 2>&1; then
    /bin/echo "weekenduo-ci: new Colima hostagent is running but colima status failed; no runtime stamp recorded" >&2
    return 1
  fi
  if ! wait_docker_ready; then
    /bin/echo "weekenduo-ci: new Colima hostagent is running but Docker is not ready via $docker_host; no runtime stamp recorded" >&2
    return 1
  fi

  local final_real
  final_real="$(/usr/bin/readlink -f "$colima_link" 2>/dev/null || true)"
  if [ -z "$final_real" ] || [ "$final_real" != "$colima_real" ]; then
    /bin/echo "weekenduo-ci: Colima profile runtime changed during recovery ($colima_real -> ${final_real:-unresolved}); no runtime stamp recorded" >&2
    return 1
  fi

  local tmp_stamp="$state_dir/colima-runtime.tmp.$$"
  /usr/bin/printf '%s\n' "$colima_real" > "$tmp_stamp"
  /bin/mv -f "$tmp_stamp" "$stamp"
  /bin/echo "weekenduo-ci: verified and recorded Colima runtime $colima_real" >&2
  return 0
}

rc=0
/usr/bin/lockf -k -t "$lock_timeout" "$lock_file" \
  /bin/bash -c "$(declare -f colima_guard); colima_guard" || rc=$?
if [ "$rc" -ne 0 ]; then
  if [ "$rc" -eq 75 ]; then
    /bin/echo "weekenduo-ci: timed out after ${lock_timeout}s waiting for the Colima lifecycle lock $lock_file; check active jobs before retrying" >&2
  fi
  exit "$rc"
fi
