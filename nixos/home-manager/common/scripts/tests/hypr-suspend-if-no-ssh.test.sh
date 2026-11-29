#!/usr/bin/env bash
# Tests for hypr-suspend-if-no-ssh. ss/systemctl/notify-send are stubs.
#
# Usage: bash nixos/home-manager/common/scripts/tests/hypr-suspend-if-no-ssh.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SUSPEND="$SCRIPT_DIR/hypr-suspend-if-no-ssh"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hypr-suspend-test.XXXXXX")" && pwd -P)
SHIM="$WORK/shim"
NO_SS="$WORK/no-ss"
LOG="$WORK/calls"
mkdir -p "$SHIM" "$NO_SS"
trap 'rm -rf "$WORK"' EXIT

cat > "$SHIM/ss" <<'SH'
#!/usr/bin/env bash
printf 'ss %s\n' "$*" >> "$LOG"
if [ -n "${SS_ACTIVE:-}" ]; then
    echo 'ESTAB 0 0 10.0.0.1:22 10.0.0.2:50000'
fi
SH

cat > "$SHIM/systemctl" <<'SH'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$LOG"
SH

cat > "$SHIM/notify-send" <<'SH'
#!/usr/bin/env bash
printf 'notify-send %s\n' "$*" >> "$LOG"
SH

chmod +x "$SHIM"/*
cp "$SHIM/systemctl" "$SHIM/notify-send" "$NO_SS/"
export PATH="$SHIM:$PATH"
export LOG

FAIL=0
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

# --- no SSH session: suspend ------------------------------------------------
: > "$LOG"
bash "$SUSPEND"
check_contains "no SSH suspends" 'systemctl suspend'
check_not_contains "no SSH does not notify" 'notify-send'

# --- active SSH session: skip ----------------------------------------------
: > "$LOG"
SS_ACTIVE=1 bash "$SUSPEND"
check_contains "active SSH notifies" 'notify-send'
check_not_contains "active SSH does not suspend" 'systemctl suspend'
check_contains "active SSH checks port 22" 'sport = :22'

# --- ss unavailable: still suspend -----------------------------------------
: > "$LOG"
BASH_BIN=$(type -P bash)
ln -sf "$BASH_BIN" "$NO_SS/bash"
PATH="$NO_SS" "$BASH_BIN" "$SUSPEND"
check_contains "missing ss falls back to suspend" 'systemctl suspend'

if [ "$FAIL" -ne 0 ]; then
  echo "hypr-suspend-if-no-ssh tests failed"
  exit 1
fi
echo "hypr-suspend-if-no-ssh tests passed"
