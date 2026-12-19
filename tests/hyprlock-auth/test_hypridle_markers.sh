#!/usr/bin/env bash
# Checks the rendered hypridle marker listeners and unit cleanup commands.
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

CONF=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.xdg.configFile."hypr/hypridle.conf".text' 2>/dev/null) || {
  echo "FAIL could not evaluate hypridle.conf"
  exit 1
}

blocks=()
cur=""
in_block=0
while IFS= read -r line; do
  if [[ "$line" =~ ^listener[[:space:]]*\{ ]]; then
    in_block=1
    cur="$line"$'\n'
    continue
  fi
  if [ "$in_block" -eq 1 ]; then
    cur+="$line"$'\n'
    if [[ "$line" =~ ^\}[[:space:]]*$ ]]; then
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
check "rendered config has timeout=2 listener" test -n "$short_block"
check "2s listener ignores inhibitors" bash -c "printf '%s\n' \"\$1\" | grep -Eq '^[[:space:]]*ignore_inhibit[[:space:]]*=[[:space:]]*true[[:space:]]*\$'" _ "$short_block"
check "2s listener marks short marker" bash -c "printf '%s\n' \"\$1\" | grep -Fq 'hypr-idle-marker mark hypridle-idle-2s'" _ "$short_block"
check "2s listener unmarks short marker on resume" bash -c "printf '%s\n' \"\$1\" | grep -Fq 'hypr-idle-marker unmark hypridle-idle-2s'" _ "$short_block"

long_block=$(block_with_timeout 60 || true)
check "rendered config has timeout=60 listener" test -n "$long_block"
check "60s listener ignores inhibitors" bash -c "printf '%s\n' \"\$1\" | grep -Eq '^[[:space:]]*ignore_inhibit[[:space:]]*=[[:space:]]*true[[:space:]]*\$'" _ "$long_block"
check "60s listener marks absence marker" bash -c "printf '%s\n' \"\$1\" | grep -Fq 'hypr-idle-marker mark hyprlock-absence-idle'" _ "$long_block"
check "60s listener unmarks absence marker on resume" bash -c "printf '%s\n' \"\$1\" | grep -Fq 'hypr-idle-marker unmark hyprlock-absence-idle'" _ "$long_block"

start_pre=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.systemd.user.services.hypridle.Service.ExecStartPre' 2>/dev/null || true)
stop_post=$(nix eval --raw '.#nixosConfigurations.yogabook-gen10.config.home-manager.users.gentooway.systemd.user.services.hypridle.Service.ExecStopPost' 2>/dev/null || true)
check "hypridle start clears managed markers" bash -c '[[ "$1" == *hypr-idle-marker* && "$1" == *clear* ]]' _ "$start_pre"
check "hypridle stop clears managed markers" bash -c '[[ "$1" == *hypr-idle-marker* && "$1" == *clear* ]]' _ "$stop_post"

if [ "$FAIL" -ne 0 ]; then
  echo "hypridle marker config tests failed"
  exit 1
fi
echo "hypridle marker config tests passed"
