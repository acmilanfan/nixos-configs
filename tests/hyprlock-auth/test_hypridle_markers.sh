#!/usr/bin/env bash
# Checks the rendered hypridle marker listeners and unit cleanup commands.
# Marker listeners run in a dedicated hypridle instance with D-Bus/systemd
# inhibitor tracking disabled, because hypridle 0.1.7 recreates all idle
# notifications on inhibitor release without firing their on-resume.
#
# Usage: bash tests/hyprlock-auth/test_hypridle_markers.sh
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/hypridle-markers-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

FAIL=0
check() {
  local label=$1
  shift
  if "$@"; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s\n' "$label"
    FAIL=1
  fi
}

MAIN_CONF=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.xdg.configFile."hypr/hypridle.conf".text' 2>/dev/null) || {
  echo "FAIL could not evaluate main hypridle.conf"
  exit 1
}
check "main hypridle config has no marker listeners" bash -c '[[ "$1" != *hypr-idle-marker* ]]' _ "$MAIN_CONF"
for host in yogabook-gen10 t480-home vm-hyprland; do
  hm=".#nixosConfigurations.$host.config.home-manager.users.gentooway"
  rendered=$(nix eval --raw "$hm.xdg.configFile.\"hypr/hypridle.conf\".text") || exit 1
  check "$host delegates inhibition" grep -Eq '^[[:space:]]*inhibit_sleep[[:space:]]*=[[:space:]]*0$' <<<"$rendered"
  check "$host prepares lock" grep -Eq 'before_sleep_cmd[[:space:]]*=.*/bin/hypr-sleep-prepare$' <<<"$rendered"
  check "$host distinguishes actual resume" grep -Eq 'after_sleep_cmd[[:space:]]*=.*/bin/hypr-resume-display --after-sleep$' <<<"$rendered"
  check "$host keeps idle wake separate" grep -Eq 'on-resume[[:space:]]*=.*/bin/hypr-resume-display;' <<<"$rendered"
  guard=$(nix eval --json "$hm.systemd.user.services.hypr-sleep-guard.Install.WantedBy") || exit 1
  check "$host guard starts with session" grep -Fq '"hyprland-session.target"' <<<"$guard"
done

CONF=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.xdg.configFile."hypr/hypridle-markers.conf".text' 2>/dev/null) || {
  echo "FAIL could not evaluate hypridle-markers.conf"
  exit 1
}

check "marker config ignores D-Bus inhibitors" bash -c \
  'printf "%s\n" "$1" | grep -Eq "^[[:space:]]*ignore_dbus_inhibit[[:space:]]*=[[:space:]]*(1|true)[[:space:]]*$"' _ "$CONF"
check "marker config ignores systemd inhibitors" bash -c \
  'printf "%s\n" "$1" | grep -Eq "^[[:space:]]*ignore_systemd_inhibit[[:space:]]*=[[:space:]]*(1|true)[[:space:]]*$"' _ "$CONF"
check "marker config disables sleep inhibition" bash -c \
  'printf "%s\n" "$1" | grep -Eq "^[[:space:]]*inhibit_sleep[[:space:]]*=[[:space:]]*0[[:space:]]*$"' _ "$CONF"

blocks=()
cur=""
in_block=0
while IFS= read -r line; do
  if [[ "$line" =~ ^[[:space:]]*listener[[:space:]]*\{ ]]; then
    in_block=1
    cur="$line"$'\n'
    continue
  fi
  if [ "$in_block" -eq 1 ]; then
    cur+="$line"$'\n'
    if [[ "$line" =~ ^[[:space:]]*\}[[:space:]]*$ ]]; then
      blocks+=("$cur")
      in_block=0
      cur=""
    fi
  fi
done <<< "$CONF"

block_with_timeout() {
  local timeout=$1 block
  for block in "${blocks[@]}"; do
    if grep -Eq "^[[:space:]]*timeout=$timeout[[:space:]]*\$" <<< "$block"; then
      printf '%s' "$block"
      return 0
    fi
  done
  return 1
}

short_block=$(block_with_timeout 2 || true)
check "marker config has timeout=2 listener" test -n "$short_block"
check "2s listener ignores inhibitors" bash -c "printf '%s\n' \"\$1\" | grep -Eq '^[[:space:]]*ignore_inhibit[[:space:]]*=[[:space:]]*true[[:space:]]*\$'" _ "$short_block"
check "2s listener marks short marker" bash -c "printf '%s\n' \"\$1\" | grep -Fq 'hypr-idle-marker mark hypridle-idle-2s'" _ "$short_block"
check "2s listener unmarks short marker on resume" bash -c "printf '%s\n' \"\$1\" | grep -Fq 'hypr-idle-marker unmark hypridle-idle-2s'" _ "$short_block"

long_block=$(block_with_timeout 60 || true)
check "marker config has timeout=60 listener" test -n "$long_block"
check "60s listener ignores inhibitors" bash -c "printf '%s\n' \"\$1\" | grep -Eq '^[[:space:]]*ignore_inhibit[[:space:]]*=[[:space:]]*true[[:space:]]*\$'" _ "$long_block"
check "60s listener marks absence marker" bash -c "printf '%s\n' \"\$1\" | grep -Fq 'hypr-idle-marker mark hyprlock-absence-idle'" _ "$long_block"
check "60s listener unmarks absence marker on resume" bash -c "printf '%s\n' \"\$1\" | grep -Fq 'hypr-idle-marker unmark hyprlock-absence-idle'" _ "$long_block"

marker_start=$(nix eval --json '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.systemd.user.services.hypridle-markers.Service.ExecStart' 2>/dev/null || true)
marker_pre=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.systemd.user.services.hypridle-markers.Service.ExecStartPre' 2>/dev/null || true)
marker_post=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.systemd.user.services.hypridle-markers.Service.ExecStopPost' 2>/dev/null || true)
check "dedicated hypridle marker service runs the marker config" \
  bash -c '[[ "$1" == *hypridle* && "$1" == *" -c "* && "$1" == *hypridle-markers.conf* ]]' _ "$marker_start"
check "marker service start clears managed markers" bash -c '[[ "$1" == *hypr-idle-marker* && "$1" == *clear* ]]' _ "$marker_pre"
check "marker service stop clears managed markers" bash -c '[[ "$1" == *hypr-idle-marker* && "$1" == *clear* ]]' _ "$marker_post"

start_pre=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.systemd.user.services.hypridle.Service.ExecStartPre' 2>/dev/null || true)
stop_post=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.systemd.user.services.hypridle.Service.ExecStopPost' 2>/dev/null || true)
check "main hypridle start clears managed markers" bash -c '[[ "$1" == *hypr-idle-marker* && "$1" == *clear* ]]' _ "$start_pre"
check "main hypridle stop clears managed markers" bash -c '[[ "$1" == *hypr-idle-marker* && "$1" == *clear* ]]' _ "$stop_post"

if [ "$FAIL" -ne 0 ]; then
  echo "hypridle marker config tests failed"
  exit 1
fi
echo "hypridle marker config tests passed"
